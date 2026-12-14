#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
  printf 'Fairbooru Key Vault retrieval failed: %s\n' "$1" >&2
  exit 1
}

TARGET=${1:-}
AZURE_CLI=${AZURE_CLI:-az}
VAULT_NAME=${FAIRBOORU_KEY_VAULT_NAME:-}
SUBSCRIPTION_ID=${AZURE_SUBSCRIPTION_ID:-}
SECRET_PREFIX=${FAIRBOORU_KEY_VAULT_SECRET_PREFIX:-}
OPTIONAL_SECRETS=${FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS:-}
ACCESS_MODE=${FAIRBOORU_KEY_VAULT_ACCESS_MODE:-}
ACCESS_APPROVED=${FAIRBOORU_KEY_VAULT_ACCESS_APPROVED:-}
sign_in_only=${FAIRBOORU_SIGN_IN_ONLY:-false}
local_storage=${FAIRBOORU_LOCAL_STORAGE:-false}
art_access=${FAIRBOORU_ART_ACCESS:-false}
if [[ $art_access == true && ( $local_storage != true || $OPTIONAL_SECRETS != janny-token ) ]]; then
  fail 'Art access requires the development storage mode and its Janny token.'
fi
if [[ $local_storage == true && ( $TARGET != development || $sign_in_only != false ||
      ( -n $OPTIONAL_SECRETS && $OPTIONAL_SECRETS != janny-token ) ) ]]; then
  fail 'Local storage is development-only and permits only the optional Janny integration.'
fi
if [[ $sign_in_only == true && ( $TARGET != development || -n $OPTIONAL_SECRETS ) ]]; then
  fail 'The sign-in trial is limited to development without optional integrations.'
fi

case "$TARGET" in
  development)
    DEFAULT_DIR=/mnt/user/appdata/fairbooru-dev
    expected_prefix=fairbooru-development-
    ;;
  production)
    DEFAULT_DIR=/mnt/user/appdata/fairbooru-prod
    expected_prefix=fairbooru-production-
    ;;
  *)
    fail 'target must be development or production.'
    ;;
esac

CONFIG_DIR=${FAIRBOORU_TEST_MODE:+${FAIRBOORU_TEST_DEPLOY_DIR:-}}
CONFIG_DIR=${CONFIG_DIR:-$DEFAULT_DIR}

if [ "$ACCESS_APPROVED" != 'true' ]; then
  fail 'Key Vault access model has not been explicitly approved.'
fi
case "$ACCESS_MODE" in
  shared-access-policy-broad | shared-rbac-secret-scope | shared-rbac-vault-wide)
    [[ "$VAULT_NAME" == 'janny-keys' ]] ||
      fail 'the selected shared-vault access mode requires the existing janny-keys vault.'
    ;;
  dedicated-vault-rbac)
    [[ "$VAULT_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9-]{1,22}[A-Za-z0-9]$ ]] ||
      fail 'dedicated-vault-rbac requires a valid environment-specific Key Vault name.'
    ;;
  *)
    fail 'choose a documented FAIRBOORU_KEY_VAULT_ACCESS_MODE before retrieving secrets.'
    ;;
esac
[[ "$SUBSCRIPTION_ID" =~ ^[0-9a-fA-F-]{36}$ ]] ||
  fail 'the environment-specific Azure subscription ID is required.'
[ "$SECRET_PREFIX" = "$expected_prefix" ] ||
  fail "FAIRBOORU_KEY_VAULT_SECRET_PREFIX must be $expected_prefix for $TARGET."
[ -d "$CONFIG_DIR" ] || fail 'the target appdata directory is missing.'
[ -r "$CONFIG_DIR/.env" ] || fail 'the target non-secret .env is missing or unreadable.'

if [[ "${FAIRBOORU_TEST_MODE:-}" != '1' ]]; then
  [ "$CONFIG_DIR" = "$DEFAULT_DIR" ] ||
    fail 'the runtime secret destination must match the selected target appdata path.'
fi

umask 077
WORK_DIR=$(mktemp -d "$CONFIG_DIR/.secret-refresh.XXXXXX")
chmod 700 "$WORK_DIR"
cleanup() {
  [ -z "${WORK_DIR:-}" ] || rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if ! "$AZURE_CLI" account show \
  --query id --output tsv --only-show-errors \
  >"$WORK_DIR/subscription" 2>"$WORK_DIR/azure.err"; then
  fail 'Azure CLI is not authenticated with the selected OIDC identity.'
fi
[ "$(cat "$WORK_DIR/subscription")" = "$SUBSCRIPTION_ID" ] ||
  fail 'the authenticated Azure subscription does not match the selected environment.'

if ! "$AZURE_CLI" keyvault show \
  --name "$VAULT_NAME" \
  --query properties.enableRbacAuthorization \
  --output tsv \
  --only-show-errors >"$WORK_DIR/rbac-mode" 2>"$WORK_DIR/azure.err"; then
  fail 'unable to verify the Key Vault authorization mode; no secrets were read.'
fi
rbac_mode=$(tr '[:upper:]' '[:lower:]' <"$WORK_DIR/rbac-mode" | tr -d '[:space:]')
case "$ACCESS_MODE" in
  shared-access-policy-broad)
    [ "$rbac_mode" = 'false' ] ||
      fail 'the selected access-policy mode does not match the vault authorization mode.'
    ;;
  shared-rbac-secret-scope | shared-rbac-vault-wide | dedicated-vault-rbac)
    [ "$rbac_mode" = 'true' ] ||
      fail 'RBAC access was selected, but the vault is not configured for Azure RBAC.'
    ;;
esac

qualified_name() {
  case "$1" in
    fairbooru-google-workspace-client-secret)
      printf '%s' "$1"
      ;;
    *)
      printf '%s%s' "$SECRET_PREFIX" "$1"
      ;;
  esac
}

fetch_secret() {
  local env_key=$1
  local secret_suffix=$2
  local output_file=$3
  local secret_name
  local value_file="$WORK_DIR/value"
  secret_name=$(qualified_name "$secret_suffix")

  if ! "$AZURE_CLI" keyvault secret download \
    --vault-name "$VAULT_NAME" \
    --name "$secret_name" \
    --file "$value_file" \
    --encoding utf-8 \
    --overwrite \
    --only-show-errors \
    --output none 2>"$WORK_DIR/azure.err"; then
    fail "unable to retrieve required secret '$secret_name'; deployment stopped."
  fi

  [ -s "$value_file" ] || fail "required secret '$secret_name' is empty."
  if ! LC_ALL=C tr -d '\000\r\n' <"$value_file" >"$WORK_DIR/one-line" ||
    ! cmp -s "$value_file" "$WORK_DIR/one-line"; then
    fail "secret '$secret_name' contains an unsupported control character or multiple lines."
  fi
  if grep -Fxq '__FAIRBOORU_FILL_ME__' "$value_file"; then
    fail "secret '$secret_name' still contains the setup placeholder."
  fi

  {
    printf '%s=' "$env_key"
    cat "$value_file"
    printf '\n'
  } >>"$output_file"
  rm -f "$value_file"
}

write_secret_file() {
  local file=$1
  shift
  : >"$WORK_DIR/$file"
  while (($#)); do
    fetch_secret "$1" "$2" "$WORK_DIR/$file"
    shift 2
  done
  chmod 600 "$WORK_DIR/$file"
}

app_secrets=(
  SECRET_KEY_BASE secret-key-base
  DATABASE_URL database-url
  ANONYMOUS_NAME_SALT anonymous-name-salt
  PASSWORD_PEPPER password-pepper
  OTP_SECRET_KEY otp-secret-key
)
if [[ $sign_in_only == true || $local_storage == true ]]; then
  # The release requires these env names even when no provider is configured.
  # Never forward working storage or SMTP credentials to disabled endpoints.
  write_secret_file .secrets.env "${app_secrets[@]}"
  if [[ $art_access != true ]]; then
    printf '%s\n' SMTP_USERNAME=disabled SMTP_PASSWORD=disabled >>"$WORK_DIR/.secrets.env"
  fi
  printf '%s\n' AWS_ACCESS_KEY_ID=disabled AWS_SECRET_ACCESS_KEY=disabled >"$WORK_DIR/.web.secrets.env"
  cat "$WORK_DIR/.web.secrets.env" >>"$WORK_DIR/.secrets.env"
else
  write_secret_file .secrets.env "${app_secrets[@]}" \
    SMTP_USERNAME smtp-username \
    SMTP_PASSWORD smtp-password \
    AWS_ACCESS_KEY_ID s3-access-key-id \
    AWS_SECRET_ACCESS_KEY s3-secret-access-key
  write_secret_file .web.secrets.env \
    AWS_ACCESS_KEY_ID web-s3-access-key-id \
    AWS_SECRET_ACCESS_KEY web-s3-secret-access-key
fi

write_secret_file .postgres.secrets.env \
  POSTGRES_PASSWORD postgres-password

write_secret_file .google-workspace.secrets.env \
  GOOGLE_WORKSPACE_CLIENT_SECRET fairbooru-google-workspace-client-secret

: >"$WORK_DIR/optional.env"
optional_alt_access=0
optional_alt_secret=0
if [ -n "$OPTIONAL_SECRETS" ]; then
  IFS=',' read -r -a configured_optional <<<"$OPTIONAL_SECRETS"
  declare -A seen_optional=()
  for secret_suffix in "${configured_optional[@]}"; do
    [ -n "$secret_suffix" ] || fail 'optional Key Vault secret list contains an empty entry.'
    case "$secret_suffix" in
      alt-s3-access-key-id | alt-s3-secret-access-key | camo-key | janny-token | hcaptcha-secret-key | tumblr-api-key) ;;
      *) fail "optional Key Vault secret '$secret_suffix' is not supported." ;;
    esac
    [ -z "${seen_optional[$secret_suffix]:-}" ] ||
      fail "optional Key Vault secret '$secret_suffix' is listed more than once."
    seen_optional[$secret_suffix]=1
  done
  [ -z "${seen_optional[alt-s3-access-key-id]:-}" ] || optional_alt_access=1
  [ -z "${seen_optional[alt-s3-secret-access-key]:-}" ] || optional_alt_secret=1
  [ "$optional_alt_access" -eq "$optional_alt_secret" ] ||
    fail 'optional secondary R2 credentials must be configured together.'

  for mapping in \
    'ALT_AWS_ACCESS_KEY_ID alt-s3-access-key-id' \
    'ALT_AWS_SECRET_ACCESS_KEY alt-s3-secret-access-key' \
    'CAMO_KEY camo-key' \
    'FAIRBOORU_JANNY_TOKEN janny-token' \
    'HCAPTCHA_SECRET_KEY hcaptcha-secret-key' \
    'TUMBLR_API_KEY tumblr-api-key'; do
    read -r env_key secret_suffix <<<"$mapping"
    if [ -n "${seen_optional[$secret_suffix]:-}" ]; then
      fetch_secret "$env_key" "$secret_suffix" "$WORK_DIR/optional.env"
    fi
  done
fi
cat "$WORK_DIR/optional.env" >>"$WORK_DIR/.secrets.env"
chmod 600 "$WORK_DIR/.secrets.env"

for file in .secrets.env .postgres.secrets.env .web.secrets.env .google-workspace.secrets.env; do
  [ ! -L "$CONFIG_DIR/$file" ] || fail 'a secrets-file destination is a symbolic link.'
  if [ -e "$CONFIG_DIR/$file" ] && [ ! -f "$CONFIG_DIR/$file" ]; then
    fail 'a secrets-file destination is not a regular file.'
  fi
done

for file in .secrets.env .postgres.secrets.env .web.secrets.env .google-workspace.secrets.env; do
  mv -f "$WORK_DIR/$file" "$CONFIG_DIR/$file"
  chmod 600 "$CONFIG_DIR/$file"
done

printf 'Fairbooru %s runtime secret files were refreshed from its Key Vault.\n' "$TARGET"
