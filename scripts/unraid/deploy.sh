#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
  printf 'Fairbooru deployment failed: %s\n' "$1" >&2
  exit 1
}

read_value() {
  awk -F= -v key="$1" '
    $1 == key {
      count++
      value = substr($0, index($0, "=") + 1)
    }
    END {
      if (count != 1) exit 1
      print value
    }
  ' "$2"
}

key_exists() {
  awk -F= -v key="$1" '$1 == key { found = 1 } END { exit !found }' "$2"
}

require_value() {
  local value
  value=$(read_value "$1" "$ENV_FILE") ||
    fail "Required non-secret key $1 is missing or duplicated in the target .env."
  [ -n "$value" ] || fail "Required non-secret key $1 is empty in the target .env."
}

read_opt_in() {
  local value=false
  if key_exists "$1" "$ENV_FILE"; then
    value=$(read_value "$1" "$ENV_FILE") || return 1
  fi
  [[ $value == false || $value == true ]] || return 1
  printf '%s\n' "$value"
}

valid_sha() {
  [[ "$1" =~ ^[0-9a-f]{40}$ ]]
}

validate_image() {
  local key=$1
  local repository=$2
  local image
  local digest

  image=$(read_value "$key" "$RELEASE_SOURCE") ||
    fail "The release manifest is missing or duplicates $key."
  case "$image" in
    "ghcr.io/snowpity/$repository@sha256:"*) digest=${image##*@sha256:} ;;
    *) fail "$key must reference the expected GHCR package by digest." ;;
  esac
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] ||
    fail "$key does not contain a full SHA-256 digest."
}

compose_with() {
  local compose_file=$1
  local release_file=$2
  local -a storage_files=()
  local release_art=false release_relay=$smtp_relay
  shift 2
  if key_exists FAIRBOORU_DISK3_RELEASE "$release_file"; then
    [[ $TARGET == development &&
       $(read_value FAIRBOORU_DISK3_RELEASE "$release_file") == true &&
       -f "$compose_file.storage.yml" ]] || return 1
    storage_files=(--file "$compose_file.storage.yml")
    # A rollback can only enable Art if BOTH the installed release and
    # today's operator settings opted in. Never re-enable it on rollback.
    if [[ $art_access == true && $(read_value FAIRBOORU_ART_RELEASE "$release_file") == true ]]; then
      release_art=true
    else
      release_relay=mail.invalid
    fi
  fi
  # Runner environment variables otherwise override both Compose env files.
  FAIRBOORU_PROJECT_NAME="$PROJECT" FAIRBOORU_OBJECT_PREFIX="$PROJECT" \
    FAIRBOORU_ART_RELEASE="$release_art" SMTP_RELAY="$release_relay" \
    SMTP_PORT="$smtp_port" MAILER_ADDRESS="$mailer_address" \
    APP_ORIGIN="https://$DOMAIN" S3_BUCKET="$s3_bucket" S3_HOST="$s3_host" \
    "$DOCKER_BIN" compose \
    --project-name "$PROJECT" \
    --project-directory "$DEPLOY_DIR" \
    --env-file "$ENV_FILE" \
    --env-file "$release_file" \
    --file "$compose_file" "${storage_files[@]}" \
    "$@"
}

services_running() {
  local compose_file=$1
  local release_file=$2
  local running_services
  running_services=$(compose_with "$compose_file" "$release_file" ps --status running --services) ||
    return 1

  for service in app worker mediaproc web; do
    printf '%s\n' "$running_services" | grep -Fx "$service" >/dev/null || return 1
  done
}

root_healthcheck() {
  local compose_file=$1
  local release_file=$2
  local html css_path js_path
  local css_link='href="(/css/application(-[0-9a-f]+)?\.css(\?vsn=d)?)"'
  local js_link='src="(/js/archive(-[0-9a-f]+)?\.js(\?vsn=d)?)"'

  html=$(compose_with "$compose_file" "$release_file" exec -T web wget -qO- http://127.0.0.1/sessions/new) ||
    return 1

  # Phoenix production builds may add a digest and ?vsn=d to the rendered asset paths.
  [[ "$html" =~ $css_link ]] || return 1
  css_path=${BASH_REMATCH[1]}
  [[ "$html" =~ $js_link ]] || return 1
  js_path=${BASH_REMATCH[1]}
  compose_with "$compose_file" "$release_file" exec -T web wget -q --spider "http://127.0.0.1$css_path" &&
    compose_with "$compose_file" "$release_file" exec -T web wget -q --spider "http://127.0.0.1$js_path"
}

restore_previous() {
  if [ "$HAS_PREVIOUS" = '1' ]; then
    if compose_with "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE" up -d --no-deps \
      --force-recreate --wait --wait-timeout 240 app worker mediaproc web &&
      services_running "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE" &&
      root_healthcheck "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE"; then
      printf 'Previous Fairbooru %s release restored; appdata bind directories were left untouched.\n' "$TARGET" >&2
      return 0
    fi
    return 1
  fi

  compose_with "$CANDIDATE_COMPOSE" "$CANDIDATE_RELEASE" stop \
    app worker mediaproc web >/dev/null 2>&1 || true
  printf 'No previous release existed; candidate application services were stopped and appdata bind directories were left untouched.\n' >&2
}

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)
TARGET=${1:-}
RELEASE_SOURCE=${2:-}
MODE=${3:-deploy}
DOCKER_BIN=${DOCKER_BIN:-docker}
AZURE_CLI=${AZURE_CLI:-az}
FAIRBOORU_KEY_VAULT_NAME=${FAIRBOORU_KEY_VAULT_NAME:-}
FAIRBOORU_KEY_VAULT_ACCESS_MODE=${FAIRBOORU_KEY_VAULT_ACCESS_MODE:-}
FAIRBOORU_KEY_VAULT_ACCESS_APPROVED=${FAIRBOORU_KEY_VAULT_ACCESS_APPROVED:-}
FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=${FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS:-}
AZURE_SUBSCRIPTION_ID=${AZURE_SUBSCRIPTION_ID:-}
AZURE_TENANT_ID=${AZURE_TENANT_ID:-}
AZURE_CLIENT_ID=${AZURE_CLIENT_ID:-}
FAIRBOORU_KEY_VAULT_SECRET_PREFIX=${FAIRBOORU_KEY_VAULT_SECRET_PREFIX:-}
DF_BIN=${DF_BIN:-df}

case "$MODE" in
  preflight | deploy) ;;
  *) fail 'mode must be preflight or deploy.' ;;
esac

case "$TARGET" in
  development)
    PROJECT=fairbooru-dev
    DOMAIN=dev.fairbooru.org
    DEPLOY_DIR=/mnt/user/appdata/fairbooru-dev
    expected_secret_prefix=fairbooru-development-
    ;;
  production)
    PROJECT=fairbooru-prod
    DOMAIN=fairbooru.org
    DEPLOY_DIR=/mnt/user/appdata/fairbooru-prod
    expected_secret_prefix=fairbooru-production-
    ;;
  *)
    fail 'target must be development or production.'
    ;;
esac

if [ "$FAIRBOORU_KEY_VAULT_ACCESS_APPROVED" != 'true' ]; then
  fail 'Key Vault access model has not been explicitly approved; no Azure login or secret retrieval was attempted.'
fi

case "$FAIRBOORU_KEY_VAULT_ACCESS_MODE" in
  shared-access-policy-broad | shared-rbac-secret-scope | shared-rbac-vault-wide)
    [ "$FAIRBOORU_KEY_VAULT_NAME" = 'janny-keys' ] ||
      fail 'the selected shared-vault access mode requires the existing janny-keys vault.'
    ;;
  dedicated-vault-rbac)
    [[ "$FAIRBOORU_KEY_VAULT_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9-]{1,22}[A-Za-z0-9]$ ]] ||
      fail 'dedicated-vault-rbac requires a valid environment-specific Key Vault name.'
    ;;
  *)
    fail 'choose a documented FAIRBOORU_KEY_VAULT_ACCESS_MODE before granting access.'
    ;;
esac

if [ "$TARGET" = 'production' ] &&
  [ "${FAIRBOORU_PRODUCTION_ENABLED:-}" != 'true' ]; then
  fail 'production is not enabled; protect the production GitHub Environment before setting FAIRBOORU_PRODUCTION_ENABLED=true.'
fi

if [[ "${FAIRBOORU_TEST_MODE:-}" == '1' ]]; then
  DEPLOY_DIR=${FAIRBOORU_TEST_DEPLOY_DIR:?FAIRBOORU_TEST_DEPLOY_DIR is required}
  DOCKER_BIN=${FAIRBOORU_TEST_DOCKER_BIN:?FAIRBOORU_TEST_DOCKER_BIN is required}
  AZURE_CLI=${FAIRBOORU_TEST_AZURE_CLI:?FAIRBOORU_TEST_AZURE_CLI is required}
  DF_BIN=${FAIRBOORU_TEST_DF_BIN:?FAIRBOORU_TEST_DF_BIN is required}
fi

[ -n "$RELEASE_SOURCE" ] && [ -f "$RELEASE_SOURCE" ] ||
  fail 'the immutable release manifest was not found.'
[ -d "$DEPLOY_DIR" ] || fail 'the target persistent appdata directory is missing.'
[ -w "$DEPLOY_DIR" ] || fail 'the runner cannot write to the target appdata directory.'
ENV_FILE=$DEPLOY_DIR/.env
[ -f "$ENV_FILE" ] && [ -r "$ENV_FILE" ] ||
  fail 'the target non-secret .env is missing or unreadable.'

if [[ "${FAIRBOORU_TEST_MODE:-}" != '1' ]]; then
  [ "$DEPLOY_DIR" = "/mnt/user/appdata/$PROJECT" ] ||
    fail 'the target appdata path is invalid.'
fi

DATA_DIR=$DEPLOY_DIR/data
for data_name in postgres opensearch valkey; do
  if [ -L "$DATA_DIR" ] || [ -L "$DATA_DIR/$data_name" ]; then
    fail 'persistent data directories must be real paths inside the target appdata directory.'
  fi
done

for key in \
  APP_ORIGIN PGUSER PGDATABASE SITE_DOMAINS CDN_HOST \
  MAILER_ADDRESS SMTP_RELAY GOOGLE_WORKSPACE_CLIENT_ID \
  GOOGLE_WORKSPACE_REDIRECT_URI GOOGLE_WORKSPACE_HOSTED_DOMAINS \
  S3_REGION S3_SCHEME S3_HOST S3_PORT S3_BUCKET \
  FAIRBOORU_PROJECT_NAME FAIRBOORU_PRIVATE_SUBNET FAIRBOORU_WEB_IP \
  FAIRBOORU_WEB_BIND_IP FAIRBOORU_WEB_PORT FAIRBOORU_CADDY_TRUSTED_IP \
  FAIRBOORU_CADDY_REACHABILITY_CONFIRMED
do
  require_value "$key"
done
read_value FAIRBOORU_BASE_PATH "$ENV_FILE" >/dev/null ||
  fail 'FAIRBOORU_BASE_PATH must appear exactly once in the target .env.'

for key in \
  SECRET_KEY_BASE DATABASE_URL PGPASSWORD POSTGRES_PASSWORD \
  ANONYMOUS_NAME_SALT PASSWORD_PEPPER OTP_SECRET_KEY SMTP_USERNAME \
  SMTP_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY \
  WEB_AWS_ACCESS_KEY_ID WEB_AWS_SECRET_ACCESS_KEY \
  GOOGLE_WORKSPACE_CLIENT_SECRET ALT_AWS_ACCESS_KEY_ID ALT_AWS_SECRET_ACCESS_KEY \
  CAMO_KEY FAIRBOORU_JANNY_TOKEN HCAPTCHA_SECRET_KEY TUMBLR_API_KEY
do
  if key_exists "$key" "$ENV_FILE"; then
    fail "Remove $key from the host .env; application secrets must come from Key Vault."
  fi
done

app_origin=$(read_value APP_ORIGIN "$ENV_FILE")
base_path=$(read_value FAIRBOORU_BASE_PATH "$ENV_FILE")
redirect_uri=$(read_value GOOGLE_WORKSPACE_REDIRECT_URI "$ENV_FILE")
[ "$app_origin" = "https://$DOMAIN" ] ||
  fail "APP_ORIGIN must be https://$DOMAIN."
[ -z "$base_path" ] || fail 'FAIRBOORU_BASE_PATH must be empty for the root hostname.'
[ "$(read_value SITE_DOMAINS "$ENV_FILE")" = "$DOMAIN" ] ||
  fail "SITE_DOMAINS must be $DOMAIN."
[ "$(read_value CDN_HOST "$ENV_FILE")" = "$DOMAIN" ] ||
  fail "CDN_HOST must be $DOMAIN."
[ "$redirect_uri" = "$app_origin/auth/google/callback" ] ||
  fail 'GOOGLE_WORKSPACE_REDIRECT_URI must match the target hostname.'

[ "$(read_value FAIRBOORU_PROJECT_NAME "$ENV_FILE")" = "$PROJECT" ] ||
  fail "FAIRBOORU_PROJECT_NAME must be $PROJECT."
if key_exists FAIRBOORU_OBJECT_PREFIX "$ENV_FILE"; then
  fail 'Remove FAIRBOORU_OBJECT_PREFIX from the host .env. The release selects it automatically.'
fi
[ "$(read_value FAIRBOORU_WEB_BIND_IP "$ENV_FILE")" = '172.17.0.1' ] ||
  fail 'FAIRBOORU_WEB_BIND_IP must be 172.17.0.1 (the verified Docker bridge host gateway), not 0.0.0.0 or a LAN address.'
case "$TARGET" in
  development) expected_web_port=8091 ;;
  production) expected_web_port=8092 ;;
esac
[ "$(read_value FAIRBOORU_WEB_PORT "$ENV_FILE")" = "$expected_web_port" ] ||
  fail "FAIRBOORU_WEB_PORT must be $expected_web_port for $TARGET."
[ "$(read_value FAIRBOORU_CADDY_REACHABILITY_CONFIRMED "$ENV_FILE")" = 'true' ] ||
  fail 'Caddy-to-host gateway-port reachability must be verified before deployment.'
[ "$(read_value S3_REGION "$ENV_FILE")" = 'auto' ] ||
  fail 'S3_REGION must be auto for Cloudflare R2.'
[ "$(read_value S3_SCHEME "$ENV_FILE")" = 'https' ] ||
  fail 'S3_SCHEME must be https for the private Cloudflare R2 endpoint.'
[ "$(read_value S3_PORT "$ENV_FILE")" = '443' ] ||
  fail 'S3_PORT must be 443 for the private Cloudflare R2 endpoint.'
sign_in_only=false
local_storage=false
if key_exists FAIRBOORU_LOCAL_STORAGE "$ENV_FILE"; then
  local_storage=$(read_value FAIRBOORU_LOCAL_STORAGE "$ENV_FILE") ||
    fail 'Duplicate FAIRBOORU_LOCAL_STORAGE option.'
fi
if key_exists FAIRBOORU_SIGN_IN_ONLY "$ENV_FILE"; then
  sign_in_only=$(read_value FAIRBOORU_SIGN_IN_ONLY "$ENV_FILE") ||
    fail 'Duplicate FAIRBOORU_SIGN_IN_ONLY option.'
fi
art_access=$(read_opt_in FAIRBOORU_ART_ACCESS) || fail 'Invalid or duplicate FAIRBOORU_ART_ACCESS.'
workspace_relay=$(read_opt_in FAIRBOORU_WORKSPACE_RELAY) || fail 'Invalid or duplicate FAIRBOORU_WORKSPACE_RELAY.'
[[ $art_access == "$workspace_relay" ]] ||
  fail 'Art access and Workspace relay must be enabled or disabled together.'
smtp_relay=$(read_value SMTP_RELAY "$ENV_FILE")
mailer_address=$(read_value MAILER_ADDRESS "$ENV_FILE")
smtp_port=587
if key_exists SMTP_PORT "$ENV_FILE"; then
  smtp_port=$(read_value SMTP_PORT "$ENV_FILE") || fail 'Duplicate SMTP_PORT.'
fi
if [[ $art_access == true ]]; then
  [[ $TARGET == development && $local_storage == true && $sign_in_only == false ]] ||
    fail 'Art access requires the development disk 3 deployment.'
  [[ $smtp_relay == smtp-relay.gmail.com && $smtp_port == 587 &&
     $mailer_address == fairbooru@snowpity.org ]] ||
    fail 'Art access requires the approved Workspace relay, port and sender.'
  [[ $FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS == janny-token &&
     $(read_value FAIRBOORU_JANNY_ORIGIN "$ENV_FILE") == https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net ]] ||
    fail 'Art access requires the approved Janny origin and janny-token.'
elif [[ ${smtp_relay,,} == smtp-relay.gmail.com || ${smtp_relay,,} == smtp-relay.gmail.com. ]]; then
  fail 'The Workspace relay requires explicit Art access approval.'
fi
s3_host=$(read_value S3_HOST "$ENV_FILE")
s3_bucket=$(read_value S3_BUCKET "$ENV_FILE")
[[ "$s3_bucket" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] ||
  fail 'S3_BUCKET must be a bare R2 bucket name without any path or prefix.'
case "$sign_in_only" in
  true)
    [[ $TARGET == development && $s3_host == storage.invalid &&
       $s3_bucket == disabled &&
       $(read_value SMTP_RELAY "$ENV_FILE") == mail.invalid ]] ||
      fail 'Sign-in only requires development and disabled storage and mail endpoints.'
    if [[ -n $FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS ]] || key_exists FAIRBOORU_JANNY_ORIGIN "$ENV_FILE"; then
      fail 'Sign-in only cannot use optional integrations or Janny grants.'
    fi
    ;;
  false) ;;
  *) fail 'Invalid FAIRBOORU_SIGN_IN_ONLY option.' ;;
esac

case "$local_storage" in
  true)
    [[ $TARGET == development && $sign_in_only == false &&
       $s3_host == storage.invalid && $s3_bucket == disabled &&
       ( $smtp_relay == mail.invalid || $workspace_relay == true ) ]] ||
      fail 'Local storage requires development with sign-in-only off, R2 disabled and a valid mail mode.'
    if key_exists ALT_S3_BUCKET "$ENV_FILE"; then
      fail 'Local storage cannot use a replica.'
    fi
    if [[ -n $FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS ]] || key_exists FAIRBOORU_JANNY_ORIGIN "$ENV_FILE"; then
      [[ $FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS == janny-token &&
         $(read_value FAIRBOORU_JANNY_ORIGIN "$ENV_FILE") == https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net ]] ||
        fail 'Local storage requires the approved Janny origin paired with janny-token.'
    fi
    ;;
  false) ;;
  *) fail 'Invalid FAIRBOORU_LOCAL_STORAGE option.' ;;
esac
if key_exists FAIRBOORU_DISK3_RELEASE "$RELEASE_SOURCE" || key_exists FAIRBOORU_DISK3_RELEASE "$ENV_FILE"; then
  fail 'FAIRBOORU_DISK3_RELEASE is reserved for the installed release.'
fi
if key_exists FAIRBOORU_ART_RELEASE "$RELEASE_SOURCE" || key_exists FAIRBOORU_ART_RELEASE "$ENV_FILE"; then
  fail 'FAIRBOORU_ART_RELEASE is reserved for the installed release.'
fi

# Rollback recreates the previous containers with today's host settings and
# secrets. Never give real storage to a release that used bare object keys.
ACTIVE_RELEASE=$DEPLOY_DIR/active-release.env
if [[ $art_access == true ]]; then
  [[ -f $ACTIVE_RELEASE && $(read_value FAIRBOORU_DISK3_RELEASE "$ACTIVE_RELEASE") == true &&
     $(read_value FAIRBOORU_ART_RELEASE "$ACTIVE_RELEASE") =~ ^(true|false)$ ]] ||
    fail 'Deploy a compatible disk 3 release with Art and relay disabled before activation.'
fi
release_prefix=$(read_value FAIRBOORU_OBJECT_PREFIX "$RELEASE_SOURCE") ||
  fail 'The release manifest must contain exactly one FAIRBOORU_OBJECT_PREFIX.'
[ "$release_prefix" = "$PROJECT" ] ||
  fail "The release object prefix must be $PROJECT for $TARGET."
if [ -f "$ACTIVE_RELEASE" ]; then
  if key_exists FAIRBOORU_OBJECT_PREFIX "$ACTIVE_RELEASE"; then
    [ "$(read_value FAIRBOORU_OBJECT_PREFIX "$ACTIVE_RELEASE")" = "$PROJECT" ] ||
      fail 'The active release object prefix does not match the deployment target.'
  elif [ "$sign_in_only" != true ]; then
    fail 'Unsafe storage rollback. Deploy the prefix-aware release with storage disabled before enabling R2.'
  fi
fi
case "$s3_host" in
  *[!A-Za-z0-9.-]* | *..* | *. | .*)
    fail 'S3_HOST must be a hostname without a scheme, path, or malformed labels.'
    ;;
  storage.invalid) [[ $sign_in_only == true || $local_storage == true ]] || fail 'Disabling R2 requires a development mode.' ;;
  *.r2.cloudflarestorage.com) ;;
  *) fail 'S3_HOST must use the private Cloudflare R2 account endpoint.' ;;
esac

private_subnet=$(read_value FAIRBOORU_PRIVATE_SUBNET "$ENV_FILE")
[[ "$private_subnet" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/24$ ]] ||
  fail 'FAIRBOORU_PRIVATE_SUBNET must be a unique IPv4 /24 selected after inspecting Docker networks.'

[[ "$FAIRBOORU_KEY_VAULT_SECRET_PREFIX" == "$expected_secret_prefix" ]] ||
  fail "the selected GitHub Environment must set FAIRBOORU_KEY_VAULT_SECRET_PREFIX=$expected_secret_prefix."
[[ "$AZURE_SUBSCRIPTION_ID" =~ ^[0-9a-fA-F-]{36}$ &&
   "$AZURE_TENANT_ID" =~ ^[0-9a-fA-F-]{36}$ &&
   "$AZURE_CLIENT_ID" =~ ^[0-9a-fA-F-]{36}$ ]] ||
  fail 'the selected GitHub Environment must provide its Azure OIDC identity identifiers.'
command -v "$AZURE_CLI" >/dev/null 2>&1 ||
  fail 'Azure CLI is required on the Crucible runner for OIDC Key Vault retrieval.'
command -v "$DOCKER_BIN" >/dev/null 2>&1 ||
  fail 'Docker CLI is required on the Crucible runner.'
command -v "$DF_BIN" >/dev/null 2>&1 ||
  fail 'df is required to verify persistent-storage capacity.'

disk_stats() {
  local path=$1
  local result
  result=$("$DF_BIN" -Pk "$path" 2>/dev/null | awk 'END { if (NR >= 2) print $4, $5 }') ||
    fail "unable to inspect free space for $path."
  [ -n "$result" ] || fail "unable to inspect free space for $path."
  printf '%s\n' "$result"
}

read -r appdata_available_kib appdata_used_percent < <(disk_stats "$DEPLOY_DIR")
[[ "$appdata_available_kib" =~ ^[0-9]+$ && "$appdata_used_percent" =~ ^[0-9]+%$ ]] ||
  fail 'appdata filesystem returned invalid free-space information.'
if ((appdata_available_kib < 10 * 1024 * 1024)); then
  fail 'less than 10 GiB is available under the target appdata filesystem; refusing to deploy persistent services.'
fi
if ((appdata_available_kib < 20 * 1024 * 1024)); then
  appdata_available_gib=$(awk -v kib="$appdata_available_kib" 'BEGIN { printf "%.1f", kib / 1048576 }')
  printf 'Fairbooru deployment warning: only %s GiB is free under target appdata; 20 GiB or more is recommended.\n' \
    "$appdata_available_gib" >&2
fi

if [[ "${FAIRBOORU_TEST_MODE:-}" != '1' ||
      "${FAIRBOORU_TEST_VALIDATE_HOST:-}" == '1' ]]; then
  [ "${GITHUB_REF:-}" = 'refs/heads/master' ] ||
    fail 'deployments may run only from trusted refs/heads/master.'
  [ "$("$DOCKER_BIN" info --format '{{.OSType}}')" = 'linux' ] ||
    fail 'the fairbooru-dev runner must use the Unraid Linux Docker engine.'

  compose_version=$("$DOCKER_BIN" compose version --short 2>/dev/null) ||
    fail 'Docker Compose is required on the Crucible runner.'
  compose_version=${compose_version#v}
  if [[ ! "$compose_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    fail 'Docker Compose 2.30.0 or newer is required for raw env-file handling.'
  fi
  compose_major=${BASH_REMATCH[1]}
  compose_minor=${BASH_REMATCH[2]}
  if ((compose_major < 2 || (compose_major == 2 && compose_minor < 30))); then
    fail 'Docker Compose 2.30.0 or newer is required for raw env-file handling.'
  fi
fi

legacy_volumes=$("$DOCKER_BIN" volume ls --format '{{.Name}}' 2>/dev/null) ||
  fail 'unable to check for legacy Docker named volumes.'
for legacy_service in postgres opensearch valkey; do
  if printf '%s\n' "$legacy_volumes" | grep -Fxq "$PROJECT-$legacy_service"; then
    fail "legacy Docker volume $PROJECT-$legacy_service was found; migrate it into $DATA_DIR/$legacy_service before deploying bind-mounted storage."
  fi
done

caddy_trusted_ip=$(read_value FAIRBOORU_CADDY_TRUSTED_IP "$ENV_FILE")
[ -n "$caddy_trusted_ip" ] ||
  fail 'FAIRBOORU_CADDY_TRUSTED_IP must identify the verified Caddy peer address.'

valid_sha "${GITHUB_SHA:-}" || fail 'the triggering GitHub SHA is invalid.'
revision=$(read_value FAIRBOORU_RELEASE_REVISION "$RELEASE_SOURCE") ||
  fail 'the release manifest is missing or duplicates FAIRBOORU_RELEASE_REVISION.'
[ "$revision" = "$GITHUB_SHA" ] ||
  fail 'the release manifest does not match the triggering GitHub SHA.'
valid_sha "$revision" || fail 'the release revision is not a full Git commit SHA.'
validate_image FAIRBOORU_APP_IMAGE fairbooru-app
validate_image FAIRBOORU_WEB_IMAGE fairbooru-web
validate_image FAIRBOORU_MEDIAPROC_IMAGE fairbooru-mediaproc
release_base_path=$(read_value FAIRBOORU_BASE_PATH "$RELEASE_SOURCE") ||
  fail 'the release manifest is missing or duplicates FAIRBOORU_BASE_PATH.'
[ -z "$release_base_path" ] ||
  fail 'release images must be built for the root URL.'

if [ "$MODE" = 'preflight' ]; then
  printf 'Fairbooru %s host configuration and Caddy reachability gate passed.\n' "$TARGET"
  exit 0
fi

LOCK_DIR=$DEPLOY_DIR/.deploy.lock
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  fail 'another deployment holds the target Fairbooru deployment lock.'
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT
trap 'exit 1' HUP INT TERM

export AZURE_CLI FAIRBOORU_KEY_VAULT_NAME AZURE_SUBSCRIPTION_ID
export FAIRBOORU_KEY_VAULT_SECRET_PREFIX FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS
export FAIRBOORU_KEY_VAULT_ACCESS_MODE FAIRBOORU_KEY_VAULT_ACCESS_APPROVED
FAIRBOORU_SIGN_IN_ONLY="$sign_in_only" FAIRBOORU_LOCAL_STORAGE="$local_storage" FAIRBOORU_ART_ACCESS="$art_access" \
  bash "$SCRIPT_DIR/fetch-key-vault-secrets.sh" "$TARGET"

for file in .secrets.env .postgres.secrets.env .web.secrets.env .google-workspace.secrets.env; do
  [ -f "$DEPLOY_DIR/$file" ] && [ -r "$DEPLOY_DIR/$file" ] ||
    fail "Key Vault runtime file $file is missing; no host secret fallback is allowed."
done

CANDIDATE_RELEASE=$DEPLOY_DIR/.candidate-release.env
CANDIDATE_COMPOSE=$DEPLOY_DIR/.candidate-$revision-compose.yml
PREVIOUS_COMPOSE=
HAS_PREVIOUS=0

mkdir -p "$DATA_DIR/postgres" "$DATA_DIR/opensearch" "$DATA_DIR/valkey"
for data_name in postgres opensearch valkey; do
  [ -d "$DATA_DIR/$data_name" ] && [ ! -L "$DATA_DIR/$data_name" ] ||
    fail "persistent data path $DATA_DIR/$data_name is not a directory inside the target appdata."
done

cp "$RELEASE_SOURCE" "$CANDIDATE_RELEASE"
chmod 600 "$CANDIDATE_RELEASE"
cp "$REPO_ROOT/docker/unraid/compose.yml" "$CANDIDATE_COMPOSE"
chmod 644 "$CANDIDATE_COMPOSE"
if [[ $local_storage == true ]]; then
  printf '\nFAIRBOORU_DISK3_RELEASE=true\nFAIRBOORU_ART_RELEASE=%s\n' "$art_access" >>"$CANDIDATE_RELEASE"
  cp "$REPO_ROOT/docker/unraid/development-storage.yml" "$CANDIDATE_COMPOSE.storage.yml"
fi

compose_candidate() {
  compose_with "$CANDIDATE_COMPOSE" "$CANDIDATE_RELEASE" "$@"
}

prepare_bind_directory() {
  local service=$1
  local command=$2
  compose_candidate run --rm --no-deps --user 0:0 --entrypoint /bin/sh \
    "$service" -c "$command"
}

compose_candidate config --quiet ||
  fail 'the target Compose configuration is invalid or missing required Key Vault files.'

if [ -f "$ACTIVE_RELEASE" ]; then
  previous_revision=$(read_value FAIRBOORU_RELEASE_REVISION "$ACTIVE_RELEASE") ||
    fail 'the active release manifest is invalid; refusing to replace running services.'
  valid_sha "$previous_revision" ||
    fail 'the active release revision is invalid; refusing to replace running services.'
  PREVIOUS_COMPOSE=$DEPLOY_DIR/compose-$previous_revision.yml
  [ -f "$PREVIOUS_COMPOSE" ] ||
    fail 'the active release Compose file is missing; refusing to guess the running configuration.'
  if key_exists FAIRBOORU_DISK3_RELEASE "$ACTIVE_RELEASE"; then
    [[ $TARGET == development && -f "$PREVIOUS_COMPOSE.storage.yml" &&
       $(read_value FAIRBOORU_DISK3_RELEASE "$ACTIVE_RELEASE") == true ]] ||
      fail 'The previous disk 3 release has no valid development storage configuration.'
  fi
  PREVIOUS_RELEASE=$DEPLOY_DIR/.previous-release.env
  cp "$ACTIVE_RELEASE" "$PREVIOUS_RELEASE"
  chmod 600 "$PREVIOUS_RELEASE"
  HAS_PREVIOUS=1
else
  if compgen -G "$DEPLOY_DIR/compose-*.yml" >/dev/null ||
    [ -f "$DEPLOY_DIR/active-release.env" ]; then
    fail 'release files exist without a valid active manifest; refusing to guess running digests.'
  fi
  orphaned_services=$(compose_candidate ps -q app worker mediaproc web) ||
    fail 'unable to inspect target services before the first deployment.'
  [ -z "$orphaned_services" ] ||
    fail 'target services exist without an active manifest; refusing to guess their image digests.'
fi

compose_candidate pull postgres opensearch valkey app worker mediaproc web
if [[ $local_storage == true ]]; then
  DOCKER_BIN="$DOCKER_BIN" bash "$SCRIPT_DIR/prepare-development-storage.sh" "$TARGET" ||
    fail 'Private disk 3 storage is unavailable. Existing application services were not stopped.'
  # A write alone does not prove the archive can serve a byte range. Keep
  # raw request details and private object names out of the Actions log.
  compose_candidate run --rm --no-deps -T app philomena eval \
    'Philomena.Release.verify_development_storage()' 2>&1 |
    awk 'match($0, /Development storage check failed during (target validation|startup|key validation|initial absence|upload|archive read|cleanup)\./) {
      print substr($0, RSTART, RLENGTH)
    }' >&2 ||
    fail 'Development storage probe failed. Existing application services were not stopped.'
  printf 'Development storage verified: signed image upload, archive HEAD and range, cleanup.\n'
fi
if [[ $local_storage == true && $FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS == janny-token ]]; then
  compose_candidate run --rm --no-deps -T app philomena eval \
    'Philomena.Archive.Janny.verify!()' >/dev/null 2>&1 ||
    fail 'Art access Janny check failed. Existing application services were not stopped.'
  printf 'Janny development service verified.\n'
fi
if [[ $art_access == true ]]; then
  compose_candidate run --rm --no-deps -T app philomena eval \
    'Philomena.Mailer.WorkspaceRelay.verify!()' >/dev/null 2>&1 ||
    fail 'Workspace STARTTLS check failed. Existing application services were not stopped.'
  printf 'Art access verified Janny and Workspace STARTTLS. No message was sent.\n'
fi
# Resolve the account inside the service image.
# shellcheck disable=SC2016
prepare_bind_directory postgres \
  'chown "$(id -u postgres):$(id -g postgres)" /var/lib/postgresql'
# Resolve the account inside the service image.
# shellcheck disable=SC2016
prepare_bind_directory opensearch \
  'chown "$(id -u opensearch):$(id -g opensearch)" /usr/share/opensearch/data'
# Resolve the account inside the service image.
# shellcheck disable=SC2016
prepare_bind_directory valkey \
  'chown "$(id -u valkey):$(id -g valkey)" /data'
compose_candidate up -d --wait --wait-timeout 300 postgres opensearch valkey

# The one-shot setup scripts use libpq directly, including nested psql calls.
# Pass the password through the subprocess environment, never a CLI argument.
setup_database() (
  PGPASSWORD=$(read_value POSTGRES_PASSWORD "$DEPLOY_DIR/.postgres.secrets.env") || exit 1
  [ -n "$PGPASSWORD" ] || exit 1
  export PGPASSWORD
  # The public Actions log must never receive database connection errors or
  # changesets that may contain private data. Report only known setup phases.
  compose_candidate run --rm --no-deps -e PGHOST=postgres -e PGPASSWORD app /usr/local/bin/setup-production "$@" 2>&1 |
    awk '/^Waiting for database to start/ { print "Waiting for PostgreSQL" }
         /^Waiting for OpenSearch/ { print "Waiting for OpenSearch" }
         /^database appears to be uninitialized/ { print "Loading initial database schema" }
         /^---- Creating search indices/ { print "Seeding search indices" }
         /^---- Generating the admin user/ { print "Seeding accounts" }
         /password authentication failed/ { print "PostgreSQL credentials do not match" }
         /InvalidURLError/ { print "Database URL rejected" }
         /could not translate host name/ { print "Database hostname unavailable" }
         /ERROR:|\*\* \(/ { print "Database setup reported an error" }'
)
setup_database --preflight

if [ "$HAS_PREVIOUS" = '1' ]; then
  if ! compose_with "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE" stop app worker mediaproc web; then
    compose_with "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE" up -d --no-deps \
      --force-recreate --wait --wait-timeout 240 app worker mediaproc web ||
      fail 'unable to restore the previous release after its stop step failed.'
    fail 'the previous release could not be stopped cleanly; no migration was attempted.'
  fi
fi

if ! setup_database; then
  if [ "$HAS_PREVIOUS" = '1' ]; then
    compose_with "$PREVIOUS_COMPOSE" "$PREVIOUS_RELEASE" up -d --no-deps \
      --force-recreate --wait --wait-timeout 240 app worker mediaproc web ||
      fail 'migration failed and the previous images could not be restored; appdata bind directories were left untouched.'
    fail 'setup-production failed; the previous image digests were restored and appdata bind directories were left untouched.'
  fi
  fail 'initial setup failed; candidate application services remain stopped and persistent volumes were left untouched.'
fi

if [ "$TARGET" = development ] && [ "$HAS_PREVIOUS" = 0 ] && [ "${FAIRBOORU_TEST_MODE:-}" != 1 ]; then
  bash "$SCRIPT_DIR/development-placeholder.sh" stop
fi

deployment_failed=0
if ! compose_candidate up -d --no-deps --force-recreate --wait --wait-timeout 240 \
  app worker mediaproc web; then
  deployment_failed=1
elif ! services_running "$CANDIDATE_COMPOSE" "$CANDIDATE_RELEASE"; then
  deployment_failed=1
elif ! root_healthcheck "$CANDIDATE_COMPOSE" "$CANDIDATE_RELEASE"; then
  deployment_failed=1
fi

if [ "$deployment_failed" = '1' ]; then
  if [ "$HAS_PREVIOUS" = '1' ]; then
    if ! restore_previous; then
      fail 'health verification failed and rollback could not restore the previous images; appdata bind directories were left untouched.'
    fi
    fail 'new images failed health verification; previous image digests were restored.'
  fi
  compose_candidate stop app worker mediaproc web >/dev/null 2>&1 || true
  fail 'initial deployment failed health verification; candidate app services were stopped and appdata bind directories were left untouched.'
fi

cp "$CANDIDATE_RELEASE" "$DEPLOY_DIR/.active-release.env.new"
chmod 600 "$DEPLOY_DIR/.active-release.env.new"
mv "$CANDIDATE_COMPOSE" "$DEPLOY_DIR/compose-$revision.yml"
if [[ $local_storage == true ]]; then
  mv "$CANDIDATE_COMPOSE.storage.yml" "$DEPLOY_DIR/compose-$revision.yml.storage.yml"
fi
mv "$DEPLOY_DIR/.active-release.env.new" "$ACTIVE_RELEASE"
printf 'Fairbooru %s deployment %s is healthy.\n' "$TARGET" "$revision"
