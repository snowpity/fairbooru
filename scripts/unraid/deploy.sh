#!/bin/sh
set -eu

fail() {
  printf '::error::%s\n' "$1" >&2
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

require_value() {
  value=$(read_value "$1" "$ENV_FILE") || fail "Required key $1 is missing from the host .env."
  [ -n "$value" ] || fail "Required key $1 is empty in the host .env."
}

valid_sha() {
  sha=$1
  [ "${#sha}" -eq 40 ] || return 1
  case "$sha" in
    *[!0-9a-f]*) return 1 ;;
    *) return 0 ;;
  esac
}

validate_image() {
  key=$1
  repository=$2
  image=$(read_value "$key" "$RELEASE_SOURCE") ||
    fail "The release manifest is missing $key."
  prefix="ghcr.io/snowpity/$repository@sha256:"

  case "$image" in
    "$prefix"*) digest=${image#"$prefix"} ;;
    *) fail "$key must reference the expected GHCR package by digest." ;;
  esac

  [ "${#digest}" -eq 64 ] || fail "$key does not contain a full SHA-256 digest."
  case "$digest" in
    *[!0-9a-f]*) fail "$key contains an invalid SHA-256 digest." ;;
  esac
}

compose_with() {
  compose_file=$1
  shift
  "$DOCKER_BIN" compose \
    --project-name "$PROJECT" \
    --project-directory "$DEPLOY_DIR" \
    --env-file "$ENV_FILE" \
    -f "$compose_file" \
    "$@"
}

compose_candidate() {
  compose_with "$CANDIDATE_COMPOSE" "$@"
}

compose_previous() {
  compose_with "$PREVIOUS_COMPOSE" "$@"
}

services_running() {
  compose_file=$1
  running_services=$(compose_with "$compose_file" ps --status running --services) || return 1

  for service in app worker mediaproc web; do
    printf '%s\n' "$running_services" | grep -Fx "$service" >/dev/null || return 1
  done
}

prefix_healthcheck() {
  compose_file=$1
  html=$(compose_with "$compose_file" exec -T web wget -qO- http://127.0.0.1/sessions/new) ||
    return 1

  printf '%s' "$html" | grep -F "href=\"$BASE_PATH/css/application.css\"" >/dev/null &&
    printf '%s' "$html" | grep -F "src=\"$BASE_PATH/js/archive.js\"" >/dev/null &&
    compose_with "$compose_file" exec -T web wget -q --spider http://127.0.0.1/css/application.css &&
    compose_with "$compose_file" exec -T web wget -q --spider http://127.0.0.1/js/archive.js
}

restore_previous() {
  if [ "$HAS_PREVIOUS" = "1" ]; then
    if compose_previous up -d --no-deps --force-recreate --wait --wait-timeout 240 \
      app worker mediaproc web &&
      services_running "$PREVIOUS_COMPOSE" &&
      prefix_healthcheck "$PREVIOUS_COMPOSE"; then
      printf 'Previous release restored. Persistent volumes were left untouched.\n' >&2
      return 0
    fi

    return 1
  fi

  compose_candidate stop app worker mediaproc web >/dev/null 2>&1 || true
  printf 'No previous image digest existed; candidate application services were stopped. Persistent volumes were left untouched.\n' >&2
}

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)
TARGET=${1:-}
RELEASE_SOURCE=${2:-}
DOCKER_BIN=docker

if [ "${FAIRBOORU_DEPLOY_TEST_MODE:-}" = "1" ]; then
  [ "$TARGET" = "development" ] || fail "Deployment tests only support the development target."
  PROJECT=fairbooru-dev
  DEPLOY_DIR=${FAIRBOORU_TEST_DEPLOY_DIR:?FAIRBOORU_TEST_DEPLOY_DIR is required}
  ENV_FILE=${FAIRBOORU_TEST_ENV_FILE:?FAIRBOORU_TEST_ENV_FILE is required}
  BASE_PATH=/fairbooru
  DOCKER_BIN=${FAIRBOORU_TEST_DOCKER_BIN:?FAIRBOORU_TEST_DOCKER_BIN is required}
else
  [ "${GITHUB_REF:-}" = "refs/heads/master" ] ||
    fail "Deployments may run only from trusted refs/heads/master."

  case "$TARGET" in
    development)
      PROJECT=fairbooru-dev
      DEPLOY_DIR=/mnt/user/appdata/fairbooru-dev
      ENV_FILE=$DEPLOY_DIR/.env
      BASE_PATH=/fairbooru
      ;;
    production)
      [ "${FAIRBOORU_PRODUCTION_ENABLED:-}" = "true" ] ||
        fail "Production is not configured. Set FAIRBOORU_PRODUCTION_ENABLED=true only after choosing a production host."
      [ "${FAIRBOORU_PRODUCTION_RUNNER_READY:-}" = "true" ] ||
        fail "Production is not configured. Register a dedicated fairbooru-production runner before enabling the target."
      PROJECT=fairbooru-production
      DEPLOY_DIR=${FAIRBOORU_PRODUCTION_DEPLOY_DIR:-}
      BASE_PATH=${FAIRBOORU_PRODUCTION_BASE_PATH:-}
      [ -n "$DEPLOY_DIR" ] || fail "Production is not configured: set FAIRBOORU_PRODUCTION_DEPLOY_DIR."
      [ -n "$BASE_PATH" ] || fail "Production is not configured: set FAIRBOORU_PRODUCTION_BASE_PATH."
      ENV_FILE=$DEPLOY_DIR/.env
      ;;
    *)
      fail "Target must be development or production."
      ;;
  esac
fi

[ -n "$RELEASE_SOURCE" ] && [ -f "$RELEASE_SOURCE" ] ||
  fail "The immutable release manifest artifact was not found."
[ -d "$DEPLOY_DIR" ] || fail "The persistent deployment directory is missing."
[ -f "$ENV_FILE" ] && [ -r "$ENV_FILE" ] ||
  fail "The host-provided .env is missing or unreadable at the configured deployment path."

case "$DEPLOY_DIR" in
  /mnt/user/appdata/*) ;;
  *)
    [ "${FAIRBOORU_DEPLOY_TEST_MODE:-}" = "1" ] ||
      fail "Deployment state must remain under /mnt/user/appdata."
    ;;
esac
case "$DEPLOY_DIR" in
  /mnt/user/appdata/[!./]*) ;;
  *)
    [ "${FAIRBOORU_DEPLOY_TEST_MODE:-}" = "1" ] ||
      fail "The deployment directory must be a normalized child of /mnt/user/appdata."
    ;;
esac
case "$DEPLOY_DIR" in
  */ | *//* | */./* | */../* | */. | */.. | *[!A-Za-z0-9._/-]*)
    [ "${FAIRBOORU_DEPLOY_TEST_MODE:-}" = "1" ] ||
      fail "The deployment directory contains an invalid path segment."
    ;;
esac
case "$BASE_PATH" in
  /*) ;;
  *) fail "The deployment base path must be an absolute path prefix." ;;
esac
case "$BASE_PATH" in
  / | */ | *//* | */../* | */./* | */. | */.. | *[!a-zA-Z0-9._~/-]*)
    fail "The deployment base path is not normalized."
    ;;
esac

valid_sha "${GITHUB_SHA:-}" || fail "The triggering GitHub SHA is invalid."
revision=$(read_value FAIRBOORU_RELEASE_REVISION "$RELEASE_SOURCE") ||
  fail "The release manifest is missing FAIRBOORU_RELEASE_REVISION."
[ "$revision" = "$GITHUB_SHA" ] ||
  fail "The release manifest does not match the triggering GitHub SHA."
valid_sha "$revision" || fail "The release revision is not a full Git commit SHA."

validate_image FAIRBOORU_APP_IMAGE fairbooru-app
validate_image FAIRBOORU_WEB_IMAGE fairbooru-web
validate_image FAIRBOORU_MEDIAPROC_IMAGE fairbooru-mediaproc
release_base_path=$(read_value FAIRBOORU_BASE_PATH "$RELEASE_SOURCE") ||
  fail "The release manifest is missing FAIRBOORU_BASE_PATH."
[ "$release_base_path" = "$BASE_PATH" ] ||
  fail "The release image base path does not match the deployment target."

for key in \
  APP_ORIGIN SECRET_KEY_BASE DATABASE_URL PGUSER PGPASSWORD PGDATABASE \
  ANONYMOUS_NAME_SALT PASSWORD_PEPPER OTP_SECRET_KEY MAILER_ADDRESS \
  SMTP_RELAY SMTP_USERNAME SMTP_PASSWORD \
  SITE_DOMAINS CDN_HOST S3_REGION S3_SCHEME S3_HOST S3_PORT S3_BUCKET \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY WEB_AWS_ACCESS_KEY_ID \
  WEB_AWS_SECRET_ACCESS_KEY \
  GOOGLE_WORKSPACE_CLIENT_ID GOOGLE_WORKSPACE_CLIENT_SECRET \
  GOOGLE_WORKSPACE_REDIRECT_URI GOOGLE_WORKSPACE_HOSTED_DOMAINS
do
  require_value "$key"
done

app_origin=$(read_value APP_ORIGIN "$ENV_FILE")
redirect_uri=$(read_value GOOGLE_WORKSPACE_REDIRECT_URI "$ENV_FILE")
case "$app_origin" in
  https://*) ;;
  *) fail "APP_ORIGIN must be the external HTTPS origin without a path." ;;
esac
app_origin_host=${app_origin#https://}
case "$app_origin_host" in
  "" | */ | */* | *'?'* | *'#'* | *@*)
    fail "APP_ORIGIN must contain only the external HTTPS origin."
    ;;
esac
expected_redirect_uri="${app_origin}${BASE_PATH}/auth/google/callback"
[ "$redirect_uri" = "$expected_redirect_uri" ] ||
  fail "GOOGLE_WORKSPACE_REDIRECT_URI must match APP_ORIGIN and the configured base path."

s3_scheme=$(read_value S3_SCHEME "$ENV_FILE")
s3_host=$(read_value S3_HOST "$ENV_FILE")
s3_port=$(read_value S3_PORT "$ENV_FILE")
[ "$(read_value S3_REGION "$ENV_FILE")" = "auto" ] ||
  fail "S3_REGION must be auto for Cloudflare R2."
[ "$s3_scheme" = "https" ] ||
  fail "S3_SCHEME must be https for the private Cloudflare R2 endpoint."
[ "$s3_port" = "443" ] ||
  fail "S3_PORT must be 443 for the private Cloudflare R2 endpoint."
case "$s3_host" in
  *[!A-Za-z0-9.-]* | *..* | *. | .*)
    fail "S3_HOST must be a hostname without a scheme, path, or malformed labels."
    ;;
  *.r2.cloudflarestorage.com) ;;
  *)
    fail "S3_HOST must use the private Cloudflare R2 account endpoint."
    ;;
esac

host_base_path=$(read_value FAIRBOORU_BASE_PATH "$ENV_FILE") ||
  fail "The host .env is missing FAIRBOORU_BASE_PATH."
[ "$host_base_path" = "$BASE_PATH" ] ||
  fail "The host .env FAIRBOORU_BASE_PATH must match the release image."

LOCK_DIR=$DEPLOY_DIR/.deploy.lock
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  fail "Another deployment holds the persistent Fairbooru deployment lock."
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT
trap 'exit 1' HUP INT TERM

ACTIVE_RELEASE=$DEPLOY_DIR/active-release.env
PREVIOUS_RELEASE=$DEPLOY_DIR/previous-release.env
CANDIDATE_RELEASE=$DEPLOY_DIR/.candidate-release.env
CANDIDATE_COMPOSE=$DEPLOY_DIR/compose-$revision.yml
ACTIVE_COMPOSE=$DEPLOY_DIR/compose.yml

cp "$RELEASE_SOURCE" "$CANDIDATE_RELEASE"
chmod 600 "$CANDIDATE_RELEASE"

app_image=$(read_value FAIRBOORU_APP_IMAGE "$CANDIDATE_RELEASE")
web_image=$(read_value FAIRBOORU_WEB_IMAGE "$CANDIDATE_RELEASE")
mediaproc_image=$(read_value FAIRBOORU_MEDIAPROC_IMAGE "$CANDIDATE_RELEASE")
sed \
  -e "s|__FAIRBOORU_PROJECT_NAME__|$PROJECT|g" \
  -e "s|__FAIRBOORU_BASE_PATH__|$BASE_PATH|g" \
  -e "s|__FAIRBOORU_APP_IMAGE__|$app_image|g" \
  -e "s|__FAIRBOORU_WEB_IMAGE__|$web_image|g" \
  -e "s|__FAIRBOORU_MEDIAPROC_IMAGE__|$mediaproc_image|g" \
  "$REPO_ROOT/docker/unraid/compose.yml" > "$CANDIDATE_COMPOSE"
chmod 644 "$CANDIDATE_COMPOSE"
if grep -q '__FAIRBOORU_' "$CANDIDATE_COMPOSE"; then
  fail "A deployment placeholder remained in the rendered Compose file."
fi

compose_candidate config --quiet

HAS_PREVIOUS=0
PREVIOUS_COMPOSE=
if [ -f "$ACTIVE_RELEASE" ]; then
  previous_revision=$(read_value FAIRBOORU_RELEASE_REVISION "$ACTIVE_RELEASE") ||
    fail "The active release manifest is invalid; refusing to replace running services."
  valid_sha "$previous_revision" || fail "The active release revision is invalid."
  PREVIOUS_COMPOSE=$DEPLOY_DIR/compose-$previous_revision.yml
  [ -f "$PREVIOUS_COMPOSE" ] ||
    fail "The active release Compose file is missing; refusing to replace running services."
  cp "$ACTIVE_RELEASE" "$PREVIOUS_RELEASE"
  chmod 600 "$PREVIOUS_RELEASE"
  HAS_PREVIOUS=1
else
  if [ -f "$ACTIVE_COMPOSE" ]; then
    fail "compose.yml exists without an active release manifest; refusing to guess the running digests."
  fi

  orphaned_services=$(compose_candidate ps -q app worker mediaproc web) ||
    fail "Unable to inspect Fairbooru services before the first deployment."
  [ -z "$orphaned_services" ] ||
    fail "Fairbooru services exist without an active release manifest; refusing to guess their image digests."
fi

compose_candidate pull app worker mediaproc web
compose_candidate up -d --wait --wait-timeout 300 postgres opensearch valkey files
compose_candidate run --rm --no-deps app /usr/local/bin/setup-production --preflight

if [ "$HAS_PREVIOUS" = "1" ]; then
  if ! compose_previous stop app worker mediaproc web; then
    compose_previous up -d --no-deps --force-recreate \
      --wait --wait-timeout 240 app worker mediaproc web ||
      fail "Unable to restore the previous release after its stop step failed."
    fail "The previous release could not be stopped cleanly; no migration was attempted."
  fi
fi

if ! compose_candidate run --rm --no-deps app /usr/local/bin/setup-production; then
  if [ "$HAS_PREVIOUS" = "1" ]; then
    compose_previous up -d --no-deps --force-recreate \
      --wait --wait-timeout 240 app worker mediaproc web ||
      fail "Migration failed and the previous image digests could not be restored. Persistent volumes were left untouched."
    fail "setup-production failed; the previous image digests were restored and persistent volumes were left untouched."
  fi

  fail "Initial setup failed. There is no previous image digest; application services remain stopped and persistent volumes were left untouched."
fi

deployment_failed=0
if ! compose_candidate up -d --no-deps --force-recreate --wait --wait-timeout 240 \
  app worker mediaproc web; then
  deployment_failed=1
elif ! services_running "$CANDIDATE_COMPOSE"; then
  deployment_failed=1
elif ! prefix_healthcheck "$CANDIDATE_COMPOSE"; then
  deployment_failed=1
fi

if [ "$deployment_failed" = "1" ]; then
  if [ "$HAS_PREVIOUS" = "1" ]; then
    compose_previous up -d --no-deps --force-recreate \
      --wait --wait-timeout 240 app worker mediaproc web ||
      fail "Health verification failed and rollback could not restore the previous images. Persistent volumes were left untouched."
    if ! services_running "$PREVIOUS_COMPOSE" || ! prefix_healthcheck "$PREVIOUS_COMPOSE"; then
      fail "Previous images started but did not pass health verification. Persistent volumes were left untouched."
    fi
    fail "The new images failed health verification; the previous image digests were restored."
  fi

  compose_candidate stop app worker mediaproc web >/dev/null 2>&1 || true
  fail "Initial deployment failed health verification. No previous image digest existed; the candidate services were stopped and persistent volumes were left untouched."
fi

cp "$CANDIDATE_RELEASE" "$DEPLOY_DIR/.active-release.env.new"
chmod 600 "$DEPLOY_DIR/.active-release.env.new"
cp "$CANDIDATE_COMPOSE" "$DEPLOY_DIR/compose.yml.new"
chmod 644 "$DEPLOY_DIR/compose.yml.new"
mv "$DEPLOY_DIR/compose.yml.new" "$ACTIVE_COMPOSE"
mv "$DEPLOY_DIR/.active-release.env.new" "$ACTIVE_RELEASE"
printf 'Fairbooru %s deployment %s is healthy.\n' "$TARGET" "$revision"
