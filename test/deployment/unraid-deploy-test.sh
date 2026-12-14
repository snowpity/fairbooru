#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fairbooru-unraid-deploy-test.XXXXXX")

case "$TMP" in
  "${TMPDIR:-/tmp}"/fairbooru-unraid-deploy-test.*) ;;
  *) printf 'Unexpected test directory.\n' >&2; exit 1 ;;
esac

cleanup() {
  rm -rf "$TMP"
}
trap cleanup EXIT

cat >"$TMP/fake-az" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$FAIRBOORU_TEST_AZURE_LOG"
case "$1 $2" in
  "account show")
    printf '%s\n' "$FAIRBOORU_TEST_SUBSCRIPTION_ID"
    ;;
  "keyvault show")
    printf '%s\n' "${FAIRBOORU_TEST_KEYVAULT_RBAC:-false}"
    ;;
  "keyvault secret")
    case "${3:-}" in
      download)
        full_name=
        file=
        while (($#)); do
          case "$1" in
            --name) full_name=$2; shift 2 ;;
            --file) file=$2; shift 2 ;;
            *) shift ;;
          esac
        done
        printf '%s\n' "$full_name" >>"$FAIRBOORU_TEST_AZURE_SECRET_NAMES"
        case "$full_name" in
          fairbooru-google-workspace-client-secret) name=$full_name ;;
          "$FAIRBOORU_TEST_SECRET_PREFIX"*) name=${full_name#"$FAIRBOORU_TEST_SECRET_PREFIX"} ;;
          *) exit 1 ;;
        esac
        [ "${FAIRBOORU_TEST_FAIL_SECRET:-}" != "$name" ] || exit 1
        [ "${FAIRBOORU_TEST_MISSING_SECRET:-}" != "$name" ] || exit 1
        if [ "${FAIRBOORU_TEST_PLACEHOLDER_SECRET:-}" = "$name" ]; then
          value='__FAIRBOORU_FILL_ME__'
        else
          case "$name" in
            database-url) value='ecto://synthetic:secret@postgres/fairbooru' ;;
            fairbooru-google-workspace-client-secret) value='synthetic-shared-google-oauth-secret' ;;
            *) value="synthetic-secret-$name" ;;
          esac
        fi
        printf '%s' "$value" >"$file"
        if [ "${FAIRBOORU_TEST_MALFORMED_SECRET:-}" = "$name" ]; then
          printf '\nsecond-line' >>"$file"
        fi
        ;;
    esac
    ;;
  *)
    exit 2
    ;;
esac
EOF
chmod +x "$TMP/fake-az"

cat >"$TMP/fake-docker" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$FAIRBOORU_TEST_DOCKER_LOG"
if [[ $* == 'compose --project-name '* ]]; then
  test "$FAIRBOORU_OBJECT_PREFIX" = "$FAIRBOORU_TEST_PROJECT"
  test "$FAIRBOORU_PROJECT_NAME" = "$FAIRBOORU_TEST_PROJECT"
  if [[ $* == *'.previous-release.env'* && $* == *' up '* ]]; then
    printf 'rollback art=%s relay=%s\n' "$FAIRBOORU_ART_RELEASE" "$SMTP_RELAY" >>"$FAIRBOORU_TEST_DOCKER_LOG"
  fi
fi

case "$*" in
  "info --format {{.OSType}}")
    printf 'linux\n'
    ;;
  "info --format {{.DockerRootDir}}")
    printf '%s\n' "$FAIRBOORU_TEST_DOCKER_ROOT"
    ;;
  "network inspect --format {{.Internal}} fairbooru-storage_default")
    printf '%s\n' "${FAIRBOORU_TEST_STORAGE_INTERNAL:-true}"
    ;;
  "ps --no-trunc --quiet --filter network=fairbooru-storage_default "*)
    printf '%064d\n' 1
    ;;
  "image inspect --format {{.Id}} andrewgaul/s3proxy@"*)
    printf 'sha256:%064d\n' 2
    ;;
  "container inspect --format {{.Image}}"*)
    printf 'sha256:%064d\n' 2
    printf '/state:bind:%s:true\n' "${FAIRBOORU_TEST_STORE_PATH:-/mnt/disk3/fairbooru/state}"
    ;;
  "volume ls --format {{.Name}}")
    if [ "${FAIRBOORU_TEST_LEGACY_VOLUME:-0}" = '1' ]; then
      printf '%s-postgres\n' "$FAIRBOORU_TEST_PROJECT"
    fi
    ;;
  "compose version --short")
    printf '2.30.0\n'
    ;;
  *"philomena eval Philomena.Archive.Janny.verify!()"* | *"philomena eval Philomena.Mailer.WorkspaceRelay.verify!()"*)
    if [[ $FAIRBOORU_ART_RELEASE == true ]]; then
      [[ $SMTP_RELAY == smtp-relay.gmail.com && $SMTP_PORT == 587 &&
         $MAILER_ADDRESS == fairbooru@snowpity.org ]] || exit 1
    else
      [[ $* == *"Janny.verify!()"* && $SMTP_RELAY == mail.invalid ]] || exit 1
    fi
    printf 'synthetic-secret-art-probe\n' >&2
    if [[ -n ${FAIRBOORU_TEST_FAIL_ART_PROBE:-} && $* == *"$FAIRBOORU_TEST_FAIL_ART_PROBE.verify!()"* ]]; then
      exit 1
    fi
    ;;
  *"philomena eval Philomena.Release.verify_development_storage()"*)
    printf 'synthetic-secret-storage-probe\n' >&2
    if [ "${FAIRBOORU_TEST_FAIL_STORAGE_PROBE:-0}" = 1 ]; then
      exit 1
    fi
    ;;
  *"run --rm --no-deps -e PGHOST=postgres -e PGPASSWORD app /usr/local/bin/setup-production"*)
    test "${PGPASSWORD:-}" = 'synthetic-secret-postgres-password'
    ;;
  *"compose"*' config --quiet')
    exit 0
    ;;
  *"ps -q app worker mediaproc web"*)
    exit 0
    ;;
  *"ps --status running --services"*)
    printf 'app\nworker\nmediaproc\nweb\n'
    ;;
  *"exec -T web wget -qO- http://127.0.0.1/sessions/new"*)
    if [ "${FAIRBOORU_TEST_DIGESTED_ASSETS:-0}" = 1 ]; then
      printf '<link href="/css/application-0123abcd.css?vsn=d"><script src="/js/archive-deadbeef.js?vsn=d"></script>'
    else
      printf 'href="/css/application.css" src="/js/archive.js"'
    fi
    ;;
  *"up -d --no-deps --force-recreate --wait --wait-timeout 240 app worker mediaproc web"*)
    case "$*" in
      *".candidate-$FAIRBOORU_TEST_CANDIDATE_SHA-compose.yml"*)
        if [ "${FAIRBOORU_TEST_FAIL_CANDIDATE_UP:-0}" = '1' ] &&
          [ ! -f "$FAIRBOORU_TEST_FAILED_MARKER" ]; then
          : >"$FAIRBOORU_TEST_FAILED_MARKER"
          exit 1
        fi
        ;;
    esac
    ;;
  *)
    ;;
esac
EOF
chmod +x "$TMP/fake-docker"

cat >"$TMP/fake-df" <<'EOF'
#!/usr/bin/env bash
set -eu
path=${@: -1}
if [ "$path" = "$FAIRBOORU_TEST_DOCKER_ROOT" ]; then
  available=${FAIRBOORU_TEST_DOCKER_FREE_KIB:-100000000}
  used=${FAIRBOORU_TEST_DOCKER_USED_PERCENT:-73}
else
  available=${FAIRBOORU_TEST_APPDATA_FREE_KIB:-100000000}
  used=50
fi
printf 'Filesystem 1024-blocks Used Available Use%% Mounted on\n'
printf 'synthetic 200000000 %s %s %s%% %s\n' "$((200000000 - available))" "$available" "$used" "$path"
EOF
chmod +x "$TMP/fake-df"

assert_absent() {
  local status=0
  grep "$@" || status=$?
  if [ "$status" != 1 ]; then
    printf 'Unexpected match or unreadable test log (%s).\n' "$status" >&2
    exit 1
  fi
}

make_env() {
  local directory=$1
  local target=$2
  local domain=$3
  local subnet=$4
  local web_ip=$5
  local project="fairbooru-$target"
  local web_port=8091
  [ "$target" != 'prod' ] || web_port=8092
  mkdir -p "$directory"
  cat >"$directory/.env" <<EOF
APP_ORIGIN=https://$domain
FAIRBOORU_BASE_PATH=
PGUSER=${target}_user
PGDATABASE=fairbooru_${target}
SITE_DOMAINS=$domain
CDN_HOST=$domain
MAILER_ADDRESS=noreply@example.test
SMTP_RELAY=smtp.example.test
SMTP_PORT=587
GOOGLE_WORKSPACE_CLIENT_ID=synthetic-client-$target
GOOGLE_WORKSPACE_REDIRECT_URI=https://$domain/auth/google/callback
GOOGLE_WORKSPACE_HOSTED_DOMAINS=example.test
S3_REGION=auto
S3_SCHEME=https
S3_HOST=0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com
S3_PORT=443
S3_BUCKET=shared-private-bucket
FAIRBOORU_PROJECT_NAME=$project
FAIRBOORU_PRIVATE_SUBNET=$subnet
FAIRBOORU_WEB_IP=$web_ip
FAIRBOORU_WEB_BIND_IP=172.17.0.1
FAIRBOORU_WEB_PORT=$web_port
FAIRBOORU_CADDY_TRUSTED_IP=172.29.0.2
FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=true
OPENSEARCH_JAVA_OPTS=-Xms1g -Xmx1g
EOF
}

make_release() {
  local directory=$1
  local revision=$2
  local digest=$3
  local prefix
  prefix=$(sed -n 's/^FAIRBOORU_PROJECT_NAME=//p' "$directory/.env")
  cat >"$directory/release.env" <<EOF
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:$digest
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:$digest
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:$digest
FAIRBOORU_RELEASE_REVISION=$revision
FAIRBOORU_BASE_PATH=
FAIRBOORU_OBJECT_PREFIX=$prefix
EOF
}

run_deploy() {
  local target=$1
  local directory=$2
  local revision=$3
  local test_project=fairbooru-dev
  local test_prefix=fairbooru-development-
  if [ "$target" = 'production' ]; then
    test_project=fairbooru-prod
    test_prefix=fairbooru-production-
  fi
  FAIRBOORU_TEST_MODE=1 \
    FAIRBOORU_TEST_VALIDATE_HOST=1 \
    FAIRBOORU_TEST_DEPLOY_DIR="$directory" \
    FAIRBOORU_TEST_DOCKER_BIN="$TMP/fake-docker" \
    FAIRBOORU_TEST_DOCKER_ROOT="$TMP/docker-root" \
    FAIRBOORU_TEST_DF_BIN="$TMP/fake-df" \
    FAIRBOORU_TEST_APPDATA_FREE_KIB="${FAIRBOORU_TEST_APPDATA_FREE_KIB:-100000000}" \
    FAIRBOORU_TEST_PROJECT="$test_project" \
    FAIRBOORU_TEST_LEGACY_VOLUME="${FAIRBOORU_TEST_LEGACY_VOLUME:-0}" \
    FAIRBOORU_TEST_AZURE_CLI="$TMP/fake-az" \
    FAIRBOORU_TEST_DOCKER_LOG="$directory/docker.log" \
    FAIRBOORU_TEST_AZURE_LOG="$directory/azure.log" \
    FAIRBOORU_TEST_AZURE_SECRET_NAMES="$directory/azure-secret-names.log" \
    FAIRBOORU_TEST_SECRET_PREFIX="$test_prefix" \
    FAIRBOORU_TEST_CANDIDATE_SHA="$revision" \
    FAIRBOORU_TEST_FAILED_MARKER="$directory/failed-once" \
    FAIRBOORU_TEST_SUBSCRIPTION_ID=11111111-1111-1111-1111-111111111111 \
    FAIRBOORU_TEST_KEYVAULT_RBAC="${FAIRBOORU_TEST_KEYVAULT_RBAC:-false}" \
    FAIRBOORU_KEY_VAULT_NAME=janny-keys \
    FAIRBOORU_KEY_VAULT_ACCESS_MODE="${FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE:-shared-access-policy-broad}" \
    FAIRBOORU_KEY_VAULT_ACCESS_APPROVED="${FAIRBOORU_TEST_KEYVAULT_ACCESS_APPROVED:-true}" \
    FAIRBOORU_KEY_VAULT_SECRET_PREFIX="$test_prefix" \
    AZURE_SUBSCRIPTION_ID=11111111-1111-1111-1111-111111111111 \
    AZURE_TENANT_ID=22222222-2222-2222-2222-222222222222 \
    AZURE_CLIENT_ID=33333333-3333-3333-3333-333333333333 \
    GITHUB_REF=refs/heads/master \
    GITHUB_SHA="$revision" \
    FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS="${FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS:-}" \
    FAIRBOORU_PRODUCTION_ENABLED="${FAIRBOORU_PRODUCTION_ENABLED:-}" \
    bash "$ROOT/scripts/unraid/deploy.sh" "$target" "$directory/release.env" deploy
}

run_preflight() {
  local target=$1
  local directory=$2
  local revision=$3
  local test_project=fairbooru-dev
  local test_prefix=fairbooru-development-
  [ "$target" != 'production' ] || test_project=fairbooru-prod
  [ "$target" != 'production' ] || test_prefix=fairbooru-production-
  local test_client_id=33333333-3333-3333-3333-333333333333
  [ "${FAIRBOORU_TEST_NO_AZURE_CLIENT_ID:-0}" != '1' ] || test_client_id=
  FAIRBOORU_TEST_MODE=1 \
    FAIRBOORU_TEST_VALIDATE_HOST=1 \
    FAIRBOORU_TEST_DEPLOY_DIR="$directory" \
    FAIRBOORU_TEST_DOCKER_BIN="$TMP/fake-docker" \
    FAIRBOORU_TEST_DOCKER_ROOT="$TMP/docker-root" \
    FAIRBOORU_TEST_DF_BIN="$TMP/fake-df" \
    FAIRBOORU_TEST_APPDATA_FREE_KIB="${FAIRBOORU_TEST_APPDATA_FREE_KIB:-100000000}" \
    FAIRBOORU_TEST_PROJECT="$test_project" \
    FAIRBOORU_TEST_LEGACY_VOLUME="${FAIRBOORU_TEST_LEGACY_VOLUME:-0}" \
    FAIRBOORU_TEST_AZURE_CLI="$TMP/fake-az" \
    FAIRBOORU_TEST_DOCKER_LOG="$directory/docker.log" \
    FAIRBOORU_TEST_AZURE_LOG="$directory/azure.log" \
    FAIRBOORU_TEST_AZURE_SECRET_NAMES="$directory/azure-secret-names.log" \
    FAIRBOORU_TEST_SECRET_PREFIX="$test_prefix" \
    FAIRBOORU_TEST_CANDIDATE_SHA="$revision" \
    FAIRBOORU_TEST_KEYVAULT_RBAC="${FAIRBOORU_TEST_KEYVAULT_RBAC:-false}" \
    FAIRBOORU_KEY_VAULT_NAME=janny-keys \
    FAIRBOORU_KEY_VAULT_ACCESS_MODE="${FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE:-shared-access-policy-broad}" \
    FAIRBOORU_KEY_VAULT_ACCESS_APPROVED="${FAIRBOORU_TEST_KEYVAULT_ACCESS_APPROVED:-true}" \
    FAIRBOORU_KEY_VAULT_SECRET_PREFIX="$test_prefix" \
    FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS="${FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS:-}" \
    AZURE_SUBSCRIPTION_ID=11111111-1111-1111-1111-111111111111 \
    AZURE_TENANT_ID=22222222-2222-2222-2222-222222222222 \
    AZURE_CLIENT_ID="$test_client_id" \
    GITHUB_REF=refs/heads/master \
    GITHUB_SHA="$revision" \
    bash "$ROOT/scripts/unraid/deploy.sh" "$target" "$directory/release.env" preflight
}

test_dev_and_production_are_separate() {
  printf 'Testing separate development and production state...\n'
  dev="$TMP/fairbooru-dev"
  prod="$TMP/fairbooru-prod"
  dev_sha=1111111111111111111111111111111111111111
  prod_sha=2222222222222222222222222222222222222222
  make_env "$dev" dev dev.fairbooru.org 172.29.246.0/24 172.29.246.2
  make_env "$prod" prod fairbooru.org 172.29.247.0/24 172.29.247.2
  printf 'FAIRBOORU_LOCAL_STORAGE=false\n' >>"$dev/.env"
  make_release "$dev" "$dev_sha" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  make_release "$prod" "$prod_sha" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  : >"$dev/docker.log"
  : >"$prod/docker.log"

  run_preflight development "$dev" "$dev_sha" >"$dev/preflight.log"
  FAIRBOORU_PRODUCTION_ENABLED=true \
    run_preflight production "$prod" "$prod_sha" >"$prod/preflight.log"
  test ! -s "$dev/azure.log"
  assert_absent -q 'compose.* up ' "$prod/docker.log"
  FAIRBOORU_OBJECT_PREFIX=fairbooru-prod FAIRBOORU_PROJECT_NAME=fairbooru-prod \
    run_deploy development "$dev" "$dev_sha" >"$dev/deploy.log"
  FAIRBOORU_PRODUCTION_ENABLED=true \
    run_deploy production "$prod" "$prod_sha" >"$prod/deploy.log"
  assert_absent -Eq '\.storage\.yml|verify_development_storage|/mnt/disk3/' "$dev/docker.log" "$prod/docker.log"

  for data_name in postgres opensearch valkey; do
    test -d "$dev/data/$data_name"
    test -d "$prod/data/$data_name" || [ ! -e "$prod/data/$data_name" ]
  done
  grep -q 'run --rm --no-deps --user 0:0 --entrypoint /bin/sh postgres' "$dev/docker.log"
  grep -q 'run --rm --no-deps --user 0:0 --entrypoint /bin/sh opensearch' "$dev/docker.log"
  grep -q 'run --rm --no-deps --user 0:0 --entrypoint /bin/sh valkey' "$dev/docker.log"
  # Match the literal container command, not this host's IDs.
  # shellcheck disable=SC2016
  grep -q 'chown "$(id -u postgres):$(id -g postgres)" /var/lib/postgresql' "$dev/docker.log"
  # Match the literal container command, not this host's IDs.
  # shellcheck disable=SC2016
  grep -q 'chown "$(id -u opensearch):$(id -g opensearch)" /usr/share/opensearch/data' "$dev/docker.log"
  # Match the literal container command, not this host's IDs.
  # shellcheck disable=SC2016
  grep -q 'chown "$(id -u valkey):$(id -g valkey)" /data' "$dev/docker.log"
  grep -qx "FAIRBOORU_RELEASE_REVISION=$dev_sha" "$dev/active-release.env"
  grep -qx 'FAIRBOORU_OBJECT_PREFIX=fairbooru-dev' "$dev/active-release.env"
  grep -qx 'SECRET_KEY_BASE=synthetic-secret-secret-key-base' "$dev/.secrets.env"
  grep -qx 'GOOGLE_WORKSPACE_CLIENT_SECRET=synthetic-shared-google-oauth-secret' "$dev/.google-workspace.secrets.env"
  test "$(grep -c 'PGHOST=postgres -e PGPASSWORD app /usr/local/bin/setup-production' "$dev/docker.log")" -eq 2
  assert_absent -q 'synthetic-secret' "$dev/docker.log"
  grep -qx 'POSTGRES_PASSWORD=synthetic-secret-postgres-password' "$dev/.postgres.secrets.env"
  grep -qx 'AWS_SECRET_ACCESS_KEY=synthetic-secret-web-s3-secret-access-key' "$dev/.web.secrets.env"
  assert_absent -q 'SECRET_KEY_BASE' "$dev/.web.secrets.env"
  assert_absent -q 'synthetic-secret' "$dev/deploy.log"
  grep -qx 'fairbooru-development-secret-key-base' "$dev/azure-secret-names.log"
  grep -qx 'fairbooru-production-secret-key-base' "$prod/azure-secret-names.log"
  assert_absent -Eq 'down -v|volume rm' "$dev/docker.log"
  assert_absent -q 'compose --project-name fairbooru-prod' "$dev/docker.log"
  grep -qx "FAIRBOORU_RELEASE_REVISION=$prod_sha" "$prod/active-release.env"
  grep -qx 'FAIRBOORU_OBJECT_PREFIX=fairbooru-prod' "$prod/active-release.env"
  grep -qx 'SECRET_KEY_BASE=synthetic-secret-secret-key-base' "$prod/.secrets.env"
  grep -qx 'GOOGLE_WORKSPACE_CLIENT_SECRET=synthetic-shared-google-oauth-secret' "$prod/.google-workspace.secrets.env"
  grep -q 'fairbooru-development-secret-key-base' "$dev/azure-secret-names.log"
  grep -q 'fairbooru-production-secret-key-base' "$prod/azure-secret-names.log"
  grep -qx 'fairbooru-google-workspace-client-secret' "$dev/azure-secret-names.log"
  grep -qx 'fairbooru-google-workspace-client-secret' "$prod/azure-secret-names.log"
  assert_absent -q 'synthetic-secret' "$prod/deploy.log"
}

test_missing_secret_preserves_old_files() {
  printf 'Testing missing Key Vault secret failure...\n'
  directory="$TMP/missing-secret"
  sha=3333333333333333333333333333333333333333
  make_env "$directory" dev dev.fairbooru.org 172.29.248.0/24 172.29.248.2
  make_release "$directory" "$sha" cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
  : >"$directory/docker.log"
  run_deploy development "$directory" "$sha" >"$directory/success.log"
  before=$(sha256sum "$directory/.secrets.env" | awk '{print $1}')

  if FAIRBOORU_TEST_MISSING_SECRET=password-pepper \
    run_deploy development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected the missing Key Vault secret to fail closed.\n' >&2
    exit 1
  fi

  after=$(sha256sum "$directory/.secrets.env" | awk '{print $1}')
  [ "$before" = "$after" ]
  grep -q "password-pepper" "$directory/failure.log"
  assert_absent -q 'synthetic-secret' "$directory/failure.log"
  grep -q 'fairbooru-development-password-pepper' "$directory/azure-secret-names.log"
}

test_malformed_secret_fails_closed() {
  printf 'Testing malformed Key Vault secret failure...\n'
  directory="$TMP/malformed-secret"
  sha=4444444444444444444444444444444444444444
  make_env "$directory" dev dev.fairbooru.org 172.29.249.0/24 172.29.249.2
  make_release "$directory" "$sha" dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
  : >"$directory/docker.log"

  if FAIRBOORU_TEST_MALFORMED_SECRET=secret-key-base \
    run_deploy development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected malformed Key Vault content to fail closed.\n' >&2
    exit 1
  fi

  [ ! -f "$directory/.secrets.env" ]
  assert_absent -q 'synthetic-secret' "$directory/failure.log"
  assert_absent -q 'compose.* up ' "$directory/docker.log"
}

test_placeholder_secret_fails_before_compose_mutation() {
  printf 'Testing unfilled Key Vault placeholder rejection...\n'
  directory="$TMP/placeholder-secret"
  sha=4444444444444444444444444444444444444445
  make_env "$directory" dev dev.fairbooru.org 172.29.248.0/24 172.29.248.2
  make_release "$directory" "$sha" ddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd1
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_PLACEHOLDER_SECRET=secret-key-base \
    run_deploy development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected the placeholder Key Vault value to fail closed.\n' >&2
    exit 1
  fi

  grep -q 'fairbooru-development-secret-key-base.*setup placeholder' "$directory/failure.log"
  assert_absent -q '__FAIRBOORU_FILL_ME__' "$directory/failure.log"
  assert_absent -q 'compose.* pull\\|compose.* up ' "$directory/docker.log"
  [ ! -f "$directory/.secrets.env" ]
}

test_failed_upgrade_restores_previous_digest() {
  printf 'Testing rollback after failed upgrade...\n'
  directory="$TMP/rollback"
  previous_sha=5555555555555555555555555555555555555555
  candidate_sha=6666666666666666666666666666666666666666
  make_env "$directory" dev dev.fairbooru.org 172.29.250.0/24 172.29.250.2
  make_release "$directory" "$candidate_sha" eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  : >"$directory/docker.log"
  cat >"$directory/active-release.env" <<EOF
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_RELEASE_REVISION=$previous_sha
FAIRBOORU_BASE_PATH=
FAIRBOORU_OBJECT_PREFIX=fairbooru-dev
EOF
  printf 'previous compose\n' >"$directory/compose-$previous_sha.yml"

  if FAIRBOORU_TEST_FAIL_CANDIDATE_UP=1 \
    run_deploy development "$directory" "$candidate_sha" >"$directory/rollback.log" 2>&1; then
    printf 'Expected the simulated candidate health failure.\n' >&2
    exit 1
  fi

  grep -qx "FAIRBOORU_RELEASE_REVISION=$previous_sha" "$directory/active-release.env"
  grep -q "compose-$previous_sha.yml" "$directory/docker.log"
  assert_absent -Eq 'down -v|volume rm' "$directory/docker.log"
  assert_absent -q 'synthetic-secret' "$directory/rollback.log"
}

test_shared_bucket_prefix_guards() {
  printf 'Testing shared bucket prefix and rollback guards before secret retrieval...\n'
  local directory scenario revision=5555555555555555555555555555555555555555
  for scenario in missing duplicate swapped override path legacy previous; do
    directory="$TMP/prefix-$scenario"
    make_env "$directory" dev dev.fairbooru.org 172.29.246.0/24 172.29.246.2
    make_release "$directory" "$revision" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    case "$scenario" in
      missing) sed -i '/^FAIRBOORU_OBJECT_PREFIX=/d' "$directory/release.env" ;;
      duplicate) printf 'FAIRBOORU_OBJECT_PREFIX=fairbooru-dev\n' >>"$directory/release.env" ;;
      swapped) sed -i 's/^FAIRBOORU_OBJECT_PREFIX=.*/FAIRBOORU_OBJECT_PREFIX=fairbooru-prod/' "$directory/release.env" ;;
      override) printf 'FAIRBOORU_OBJECT_PREFIX=fairbooru-prod\n' >>"$directory/.env" ;;
      path) sed -i 's|^S3_BUCKET=.*|S3_BUCKET=shared-private-bucket/fairbooru-prod|' "$directory/.env" ;;
      legacy) sed '/^FAIRBOORU_OBJECT_PREFIX=/d' "$directory/release.env" >"$directory/active-release.env" ;;
      previous) sed 's/fairbooru-dev/fairbooru-prod/' "$directory/release.env" >"$directory/active-release.env" ;;
    esac
    if run_preflight development "$directory" "$revision" >"$directory/failure.log" 2>&1; then
      printf 'Preflight accepted unsafe storage configuration (%s).\n' "$scenario" >&2
      exit 1
    fi
    grep -Eiq 'prefix|S3_BUCKET' "$directory/failure.log"
    [ ! -s "$directory/azure.log" ]
    [ ! -s "$directory/docker.log" ]
  done
}

test_invalid_r2_config_stops_before_up() {
  printf 'Testing invalid R2 endpoint preflight...\n'
  directory="$TMP/non-r2"
  sha=7777777777777777777777777777777777777777
  make_env "$directory" dev dev.fairbooru.org 172.29.251.0/24 172.29.251.2
  make_release "$directory" "$sha" ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
  sed 's/^S3_HOST=.*/S3_HOST=files/' "$directory/.env" >"$directory/.env.invalid"
  mv "$directory/.env.invalid" "$directory/.env"
  : >"$directory/docker.log"

  if run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected a non-R2 endpoint to fail preflight.\n' >&2
    exit 1
  fi

  if ! grep -q 'private Cloudflare R2 account endpoint' "$directory/failure.log"; then
    cat "$directory/failure.log" >&2
    printf 'Preflight did not report the expected R2 failure.\n' >&2
    exit 1
  fi
  if grep -q 'compose.* up ' "$directory/docker.log"; then
    printf 'Invalid R2 configuration reached a Compose up command.\n' >&2
    exit 1
  fi
}

test_host_secret_fallback_is_rejected() {
  printf 'Testing host .env secret fallback rejection...\n'
  directory="$TMP/host-secret"
  sha=8888888888888888888888888888888888888888
  make_env "$directory" dev dev.fairbooru.org 172.29.252.0/24 172.29.252.2
  make_release "$directory" "$sha" 9999999999999999999999999999999999999999999999999999999999999999
  printf 'SECRET_KEY_BASE=do-not-read-this-value\n' >>"$directory/.env"
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected a secret-bearing host .env to fail closed.\n' >&2
    exit 1
  fi

  grep -q 'SECRET_KEY_BASE' "$directory/failure.log"
  assert_absent -q 'do-not-read-this-value' "$directory/failure.log"
  [ ! -s "$directory/azure.log" ]
  assert_absent -q 'compose.* up ' "$directory/docker.log"
}

test_production_requires_protection_gate() {
  printf 'Testing production Environment gate...\n'
  directory="$TMP/production-gate"
  sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  make_env "$directory" prod fairbooru.org 172.29.253.0/24 172.29.253.2
  make_release "$directory" "$sha" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if run_preflight production "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected production to remain disabled without its Environment gate.\n' >&2
    exit 1
  fi

  grep -q 'protect the production GitHub Environment' "$directory/failure.log"
  [ ! -s "$directory/docker.log" ]
  [ ! -s "$directory/azure.log" ]
}

test_missing_oidc_identity_fails_before_external_access() {
  printf 'Testing missing OIDC identity failure...\n'
  directory="$TMP/missing-oidc"
  sha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  make_env "$directory" dev dev.fairbooru.org 172.29.254.0/24 172.29.254.2
  make_release "$directory" "$sha" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_NO_AZURE_CLIENT_ID=1 \
    run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected missing OIDC identity configuration to fail preflight.\n' >&2
    exit 1
  fi

  grep -q 'Azure OIDC identity identifiers' "$directory/failure.log"
  [ ! -s "$directory/docker.log" ]
  [ ! -s "$directory/azure.log" ]
}

test_key_vault_approval_gate_fails_before_login() {
  printf 'Testing Key Vault authorization approval gate...\n'
  directory="$TMP/unapproved-kv-access"
  sha=abababababababababababababababababababab
  make_env "$directory" dev dev.fairbooru.org 172.30.3.0/24 172.30.3.2
  make_release "$directory" "$sha" abababababababababababababababababababababababababababababababab
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_KEYVAULT_ACCESS_APPROVED=false \
    run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected unapproved Key Vault access to fail preflight.\n' >&2
    exit 1
  fi

  grep -q 'Key Vault access model has not been explicitly approved' "$directory/failure.log"
  [ ! -s "$directory/azure.log" ]
  [ ! -s "$directory/docker.log" ]
}

test_vault_authorization_mode_is_verified_before_secret_download() {
  printf 'Testing live vault-mode mismatch fails before secret download...\n'
  directory="$TMP/kv-mode-mismatch"
  sha=acacacacacacacacacacacacacacacacacacacac
  make_env "$directory" dev dev.fairbooru.org 172.30.4.0/24 172.30.4.2
  make_release "$directory" "$sha" acacacacacacacacacacacacacacacacacacacacacacacacacacacacacacacac
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-secret-scope \
    run_deploy development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected the Access Policies vault to fail the RBAC-mode check.\n' >&2
    exit 1
  fi

  grep -q 'vault is not configured for Azure RBAC' "$directory/failure.log"
  grep -q 'keyvault show' "$directory/azure.log"
  assert_absent -q 'keyvault secret download' "$directory/azure.log"
  assert_absent -q 'compose.* pull\\|compose.* up ' "$directory/docker.log"
}

test_rbac_mode_downloads_only_prefixed_names() {
  printf 'Testing RBAC mode with secret-level prefix mappings...\n'
  directory="$TMP/kv-rbac-mode"
  sha=adadadadadadadadadadadadadadadadadadadad
  make_env "$directory" dev dev.fairbooru.org 172.30.5.0/24 172.30.5.2
  make_release "$directory" "$sha" adadadadadadadadadadadadadadadadadadadadadadadadadadadadadadadad
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-secret-scope \
    FAIRBOORU_TEST_KEYVAULT_RBAC=true \
    run_deploy development "$directory" "$sha" >"$directory/deploy.log"

  grep -q '^fairbooru-development-secret-key-base$' "$directory/azure-secret-names.log"
  assert_absent -q '^fairbooru-production-' "$directory/azure-secret-names.log"
}

test_key_vault_access_approval_fails_before_azure_or_docker() {
  printf 'Testing vault-wide RBAC requires explicit approval before login...\n'
  directory="$TMP/unapproved-kv-model"
  sha=abababababababababababababababababababab
  make_env "$directory" dev dev.fairbooru.org 172.30.3.0/24 172.30.3.2
  make_release "$directory" "$sha" abababababababababababababababababababababababababababababababab
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-vault-wide \
    FAIRBOORU_TEST_KEYVAULT_ACCESS_APPROVED=false \
    run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected the unapproved Key Vault decision to fail preflight.\n' >&2
    exit 1
  fi

  grep -q 'Key Vault access model has not been explicitly approved' "$directory/failure.log"
  [ ! -s "$directory/docker.log" ]
  [ ! -s "$directory/azure.log" ]
}

test_vault_authorization_mode_is_checked_before_secret_get() {
  printf 'Testing vault-wide RBAC rejects an Access Policies vault...\n'
  directory="$TMP/keyvault-mode-mismatch"
  sha=acacacacacacacacacacacacacacacacacacacac
  make_env "$directory" dev dev.fairbooru.org 172.30.4.0/24 172.30.4.2
  make_release "$directory" "$sha" acacacacacacacacacacacacacacacacacacacacacacacacacacacacacacacac
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-vault-wide \
    run_deploy development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected the Access Policies vault to fail RBAC-mode validation.\n' >&2
    exit 1
  fi

  grep -q 'vault is not configured for Azure RBAC' "$directory/failure.log"
  grep -q 'keyvault show' "$directory/azure.log"
  if grep -q 'keyvault secret download' "$directory/azure.log" ||
    grep -Eq 'compose.* (pull|up) ' "$directory/docker.log"; then
    printf 'A vault-mode mismatch must stop all downloads and service changes.\n' >&2
    exit 1
  fi
}

test_rbac_mode_checks_and_downloads_prefixed_secrets() {
  printf 'Testing vault-wide RBAC requests only the target secrets and shared Google secret...\n'
  directory="$TMP/keyvault-rbac-mode"
  sha=adadadadadadadadadadadadadadadadadadadad
  make_env "$directory" dev dev.fairbooru.org 172.30.5.0/24 172.30.5.2
  make_release "$directory" "$sha" adadadadadadadadadadadadadadadadadadadadadadadadadadadadadadadad
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  FAIRBOORU_TEST_DIGESTED_ASSETS=1 \
    FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-vault-wide \
    FAIRBOORU_TEST_KEYVAULT_RBAC=true \
    run_deploy development "$directory" "$sha" >"$directory/deploy.log"

  grep -qx 'fairbooru-development-secret-key-base' "$directory/azure-secret-names.log"
  [ "$(grep -c '^fairbooru-development-' "$directory/azure-secret-names.log")" -eq 12 ]
  grep -qx 'fairbooru-google-workspace-client-secret' "$directory/azure-secret-names.log"
  [ "$(wc -l <"$directory/azure-secret-names.log")" -eq 13 ]
  grep -Fq -- '--spider http://127.0.0.1/css/application-0123abcd.css?vsn=d' "$directory/docker.log"
  grep -Fq -- '--spider http://127.0.0.1/js/archive-deadbeef.js?vsn=d' "$directory/docker.log"
}

test_unverified_caddy_route_fails_before_external_access() {
  printf 'Testing unverified Caddy route failure...\n'
  directory="$TMP/unverified-caddy-route"
  sha=cccccccccccccccccccccccccccccccccccccccc
  make_env "$directory" dev dev.fairbooru.org 172.29.255.0/24 172.29.255.2
  make_release "$directory" "$sha" cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
  sed 's/^FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=.*/FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=false/' \
    "$directory/.env" >"$directory/.env.invalid"
  mv "$directory/.env.invalid" "$directory/.env"
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected an unverified Caddy route to fail preflight.\n' >&2
    exit 1
  fi

  grep -q 'Caddy-to-host gateway-port reachability must be verified' "$directory/failure.log"
  [ ! -s "$directory/azure.log" ]
  [ ! -s "$directory/docker.log" ]
}

test_data_space_warning() {
  printf 'Testing low-but-acceptable appdata space warning...\n'
  directory="$TMP/low-appdata-warning"
  sha=dddddddddddddddddddddddddddddddddddddddd
  make_env "$directory" dev dev.fairbooru.org 172.30.0.0/24 172.30.0.2
  make_release "$directory" "$sha" dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_APPDATA_FREE_KIB=$((15 * 1024 * 1024)) \
    run_preflight development "$directory" "$sha" >"$directory/preflight.log" 2>&1; then
    :
  else
    printf 'Expected 15 GiB appdata free space to remain above the hard floor.\n' >&2
    exit 1
  fi

  grep -q 'only 15.0 GiB is free under target appdata' "$directory/preflight.log"
}

test_data_space_gate() {
  printf 'Testing appdata free-space hard floor...\n'
  directory="$TMP/low-appdata-space"
  sha=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  make_env "$directory" dev dev.fairbooru.org 172.30.1.0/24 172.30.1.2
  make_release "$directory" "$sha" eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_APPDATA_FREE_KIB=$((9 * 1024 * 1024)) \
    run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected less than 10 GiB appdata free space to fail preflight.\n' >&2
    exit 1
  fi

  grep -q 'less than 10 GiB is available under the target appdata filesystem' "$directory/failure.log"
  [ ! -s "$directory/azure.log" ]
  [ ! -s "$directory/docker.log" ]
}

test_legacy_named_volumes_are_rejected() {
  printf 'Testing legacy named-volume migration gate...\n'
  directory="$TMP/legacy-volume"
  sha=ffffffffffffffffffffffffffffffffffffffff
  make_env "$directory" dev dev.fairbooru.org 172.30.2.0/24 172.30.2.2
  make_release "$directory" "$sha" ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
  : >"$directory/docker.log"
  : >"$directory/azure.log"

  if FAIRBOORU_TEST_LEGACY_VOLUME=1 \
    run_preflight development "$directory" "$sha" >"$directory/failure.log" 2>&1; then
    printf 'Expected legacy Docker volumes to block deployment pending migration.\n' >&2
    exit 1
  fi

  grep -q 'legacy Docker volume fairbooru-dev-postgres was found' "$directory/failure.log"
  [ ! -s "$directory/azure.log" ]
}

test_optional_secrets_use_environment_prefix() {
  printf 'Testing optional prefixed Key Vault secrets...\n'
  directory="$TMP/optional-secret"
  sha=4545454545454545454545454545454545454545
  make_env "$directory" dev dev.fairbooru.org 172.29.248.16/24 172.29.248.18
  make_release "$directory" "$sha" 4545454545454545454545454545454545454545454545454545454545454545
  : >"$directory/docker.log"
  FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS='alt-s3-access-key-id,alt-s3-secret-access-key,camo-key' \
    run_deploy development "$directory" "$sha" >"$directory/deploy.log"

  grep -qx 'ALT_AWS_ACCESS_KEY_ID=synthetic-secret-alt-s3-access-key-id' "$directory/.secrets.env"
  grep -qx 'ALT_AWS_SECRET_ACCESS_KEY=synthetic-secret-alt-s3-secret-access-key' "$directory/.secrets.env"
  grep -qx 'CAMO_KEY=synthetic-secret-camo-key' "$directory/.secrets.env"
  grep -qx 'fairbooru-development-alt-s3-access-key-id' "$directory/azure-secret-names.log"
  assert_absent -q 'fairbooru-production-' "$directory/azure-secret-names.log"
}

test_shared_google_secret_for_both_targets() {
  printf 'Testing single shared Google Workspace secret name for both targets...\n'
  dev="$TMP/shared-google-dev"
  prod="$TMP/shared-google-prod"
  dev_sha=4646464646464646464646464646464646464646
  prod_sha=4747474747474747474747474747474747474747
  make_env "$dev" dev dev.fairbooru.org 172.29.248.24/24 172.29.248.26
  make_env "$prod" prod fairbooru.org 172.29.249.24/24 172.29.249.26
  make_release "$dev" "$dev_sha" 4646464646464646464646464646464646464646464646464646464646464646
  make_release "$prod" "$prod_sha" 4747474747474747474747474747474747474747474747474747474747474747
  : >"$dev/docker.log"
  : >"$prod/docker.log"

  run_deploy development "$dev" "$dev_sha" >"$dev/deploy.log"
  FAIRBOORU_PRODUCTION_ENABLED=true run_deploy production "$prod" "$prod_sha" >"$prod/deploy.log"

  for directory in "$dev" "$prod"; do
    grep -qx 'fairbooru-google-workspace-client-secret' "$directory/azure-secret-names.log"
    assert_absent -q 'fairbooru-development-google-workspace-client-secret' "$directory/azure-secret-names.log"
    assert_absent -q 'fairbooru-production-google-workspace-client-secret' "$directory/azure-secret-names.log"
    grep -qx 'GOOGLE_WORKSPACE_CLIENT_SECRET=synthetic-shared-google-oauth-secret' \
      "$directory/.google-workspace.secrets.env"
    assert_absent -q 'GOOGLE_WORKSPACE_CLIENT_SECRET' "$directory/.secrets.env"
    assert_absent -q 'synthetic-shared-google-oauth-secret' "$directory/deploy.log"
  done
  grep -qx 'GOOGLE_WORKSPACE_REDIRECT_URI=https://dev.fairbooru.org/auth/google/callback' "$dev/.env"
  grep -qx 'GOOGLE_WORKSPACE_REDIRECT_URI=https://fairbooru.org/auth/google/callback' "$prod/.env"
}

make_inert_release() {
  local directory=$1 target=$2 revision=$3 mode=$4
  if [ "$target" = production ]; then
    make_env "$directory" prod fairbooru.org 172.30.7.0/24 172.30.7.2
  else
    make_env "$directory" dev dev.fairbooru.org 172.30.6.0/24 172.30.6.2
  fi
  sed -e 's/^S3_HOST=.*/S3_HOST=storage.invalid/' \
    -e 's/^S3_BUCKET=.*/S3_BUCKET=disabled/' \
    -e 's/^SMTP_RELAY=.*/SMTP_RELAY=mail.invalid/' "$directory/.env" >"$directory/.env.login"
  mv "$directory/.env.login" "$directory/.env"
  printf '%s=true\n' "$mode" >>"$directory/.env"
  make_release "$directory" "$revision" 4848484848484848484848484848484848484848484848484848484848484848
  : >"$directory/docker.log"
  : >"$directory/azure-secret-names.log"
}

assert_core_development_secrets() {
  local directory=$1 suffix
  for suffix in secret-key-base database-url anonymous-name-salt password-pepper otp-secret-key postgres-password; do
    grep -Fxq "fairbooru-development-$suffix" "$directory/azure-secret-names.log"
  done
  grep -Fxq 'fairbooru-google-workspace-client-secret' "$directory/azure-secret-names.log"
  [ "$(wc -l <"$directory/azure-secret-names.log")" -eq 7 ]
  grep -Fxq 'GOOGLE_WORKSPACE_CLIENT_SECRET=synthetic-shared-google-oauth-secret' "$directory/.google-workspace.secrets.env"
}

test_sign_in_only_requests_exactly_seven_secrets() {
  printf 'Testing development sign-in with only application, database and Google secrets...\n'
  local directory="$TMP/sign-in-only" revision=4848484848484848484848484848484848484848
  make_inert_release "$directory" development "$revision" FAIRBOORU_SIGN_IN_ONLY
  # The current login-only deployment predates the prefix. Upgrading is safe
  # only when the previous containers can be restored without R2 access.
  sed -e '/^FAIRBOORU_OBJECT_PREFIX=/d' -e "s/$revision/1111111111111111111111111111111111111111/" \
    "$directory/release.env" >"$directory/active-release.env"
  printf 'previous compose\n' >"$directory/compose-1111111111111111111111111111111111111111.yml"
  run_preflight development "$directory" "$revision" >"$directory/preflight.log"
  [ ! -s "$directory/azure-secret-names.log" ]
  FAIRBOORU_TEST_KEYVAULT_ACCESS_MODE=shared-rbac-vault-wide \
    FAIRBOORU_TEST_KEYVAULT_RBAC=true \
    run_deploy development "$directory" "$revision" >"$directory/deploy.log"

  assert_core_development_secrets "$directory"
  assert_absent -Eq '\.storage\.yml|verify_development_storage|/mnt/disk3/' "$directory/docker.log"
  grep -Fxq "FAIRBOORU_RELEASE_REVISION=$revision" "$directory/active-release.env"
  assert_absent -Eq 'synthetic-(shared-google|secret-)' "$directory/deploy.log" "$directory/docker.log"
}

test_restricted_development_mode() {
  local mode=$1 runner=$2
  shift 2
  local scenario directory target optional revision=4949494949494949494949494949494949494949
  for scenario in production optional janny storage bucket mail sender "$@"; do
    printf 'Testing %s rejection before secret retrieval: %s...\n' "$mode" "$scenario"
    directory="$TMP/$mode-$scenario"
    target=development
    optional=
    if [ "$scenario" = production ]; then
      target=production
    fi
    make_inert_release "$directory" "$target" "$revision" "$mode"
    case "$scenario" in
      invalid)
        # Use otherwise valid R2 settings so treating an invalid value as false would pass.
        make_env "$directory" dev dev.fairbooru.org 172.30.6.0/24 172.30.6.2
        printf '%s=yes\n' "$mode" >>"$directory/.env"
        ;;
      duplicate) printf '%s=true\n' "$mode" >>"$directory/.env" ;;
      both) printf 'FAIRBOORU_SIGN_IN_ONLY=true\n' >>"$directory/.env" ;;
      replica) printf 'ALT_S3_BUCKET=other-bucket\n' >>"$directory/.env" ;;
      host-marker) printf 'FAIRBOORU_DISK3_RELEASE=true\n' >>"$directory/.env" ;;
      artifact-marker) printf 'FAIRBOORU_DISK3_RELEASE=true\n' >>"$directory/release.env" ;;
      token) optional=janny-token ;;
      optional) optional=camo-key ;;
      janny) printf 'FAIRBOORU_JANNY_ORIGIN=https://janny.example.test\n' >>"$directory/.env" ;;
      storage) sed -i 's/^S3_HOST=.*/S3_HOST=0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com/' "$directory/.env" ;;
      bucket) sed -i 's/^S3_BUCKET=.*/S3_BUCKET=fairbooru-dev/' "$directory/.env" ;;
      mail) sed -i 's/^SMTP_RELAY=.*/SMTP_RELAY=smtp.example.test/' "$directory/.env" ;;
      sender) sed -i 's/^MAILER_ADDRESS=.*/MAILER_ADDRESS=/' "$directory/.env" ;;
    esac
    # Enable the normal production gate so it cannot mask a missing mode check.
    if FAIRBOORU_PRODUCTION_ENABLED=true FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS="$optional" \
      "$runner" "$target" "$directory" "$revision" >"$directory/failure.log" 2>&1; then
      printf 'Expected %s to reject %s.\n' "$mode" "$scenario" >&2
      exit 1
    fi
    [ ! -s "$directory/azure-secret-names.log" ]
    assert_absent -Eq 'compose.* (pull|run|up) ' "$directory/docker.log"
    [ ! -f "$directory/active-release.env" ]
  done
}

test_sign_in_only_requires_google_secret() {
  printf 'Testing sign-in-only deployment with a missing shared Google secret...\n'
  local directory="$TMP/sign-in-only-missing-google" revision=5050505050505050505050505050505050505050
  make_inert_release "$directory" development "$revision" FAIRBOORU_SIGN_IN_ONLY
  if FAIRBOORU_TEST_MISSING_SECRET=fairbooru-google-workspace-client-secret \
    run_deploy development "$directory" "$revision" >"$directory/failure.log" 2>&1; then
    printf 'Expected missing Google credentials to stop the sign-in-only deployment.\n' >&2
    exit 1
  fi
  grep -Fxq 'fairbooru-google-workspace-client-secret' "$directory/azure-secret-names.log"
  grep -Fq 'fairbooru-google-workspace-client-secret' "$directory/failure.log"
  assert_absent -Eq 'synthetic-(shared-google|secret-)' "$directory/failure.log"
  assert_absent -Eq 'compose.* (pull|run|up) ' "$directory/docker.log"
  [ ! -f "$directory/.secrets.env" ]
  [ ! -f "$directory/active-release.env" ]
}

test_development_storage_upgrade() {
  printf 'Testing local storage probe before replacing the development release...\n'
  local directory="$TMP/local-storage" previous=5151515151515151515151515151515151515151
  local revision=5252525252525252525252525252525252525252 next=5353535353535353535353535353535353535353
  local probe='philomena eval Philomena.Release.verify_development_storage()'
  make_inert_release "$directory" development "$revision" FAIRBOORU_LOCAL_STORAGE
  sed "s/$revision/$previous/" "$directory/release.env" >"$directory/active-release.env"
  cp "$directory/active-release.env" "$directory/original-release.env"
  printf 'previous compose\n' >"$directory/compose-$previous.yml"
  run_preflight development "$directory" "$revision" >"$directory/preflight.log"
  [ ! -s "$directory/azure-secret-names.log" ]
  assert_absent -Eq '(^run |compose.* (pull|run|up|stop) )' "$directory/docker.log"

  if FAIRBOORU_TEST_STORAGE_INTERNAL=false \
    run_deploy development "$directory" "$revision" >"$directory/network-failure.log" 2>&1; then
    printf 'Expected the storage network to require isolation.\n' >&2
    exit 1
  fi
  grep -Fq 'network inspect --format {{.Internal}} fairbooru-storage_default' "$directory/docker.log"
  assert_absent -Eq '/mnt/disk3/|verify_development_storage| stop |setup-production$' "$directory/docker.log"
  cmp "$directory/original-release.env" "$directory/active-release.env"
  : >"$directory/docker.log"

  if FAIRBOORU_TEST_STORE_PATH=/mnt/cache/fairbooru/state \
    run_deploy development "$directory" "$revision" >"$directory/mount-failure.log" 2>&1; then
    printf 'Expected the running store to require its disk 3 bind.\n' >&2
    exit 1
  fi
  grep -Fq 'disk 3 state bind' "$directory/mount-failure.log"
  assert_absent -Eq 'src=/mnt/disk3/|verify_development_storage| stop |setup-production$' "$directory/docker.log"
  cmp "$directory/original-release.env" "$directory/active-release.env"
  : >"$directory/docker.log"

  if FAIRBOORU_TEST_FAIL_STORAGE_PROBE=1 \
    run_deploy development "$directory" "$revision" >"$directory/failure.log" 2>&1; then
    printf 'Expected a failed storage probe to keep the previous release online.\n' >&2
    exit 1
  fi
  grep -Fq "$probe" "$directory/docker.log"
  cmp "$directory/original-release.env" "$directory/active-release.env"
  grep -Fxq 'previous compose' "$directory/compose-$previous.yml"
  assert_absent -Eq ' (stop|down|restart|kill)( |$)| up .* app( |$)|setup-production$' "$directory/docker.log"
  assert_absent -Eq 'synthetic-(shared-google|secret-)' "$directory/failure.log" "$directory/docker.log"

  printf 'Testing local storage with inert cloud endpoints and seven Key Vault reads...\n'
  printf 'FAIRBOORU_SIGN_IN_ONLY=false\n' >>"$directory/.env"
  : >"$directory/docker.log"
  : >"$directory/azure-secret-names.log"
  run_deploy development "$directory" "$revision" >"$directory/deploy.log" 2>&1
  assert_core_development_secrets "$directory"
  grep -Fxq 'AWS_ACCESS_KEY_ID=disabled' "$directory/.web.secrets.env"
  grep -Fxq 'AWS_SECRET_ACCESS_KEY=disabled' "$directory/.web.secrets.env"
  [ "$(wc -l <"$directory/.web.secrets.env")" -eq 2 ]
  grep -Fxq "FAIRBOORU_RELEASE_REVISION=$revision" "$directory/active-release.env"
  grep -Fxq 'FAIRBOORU_DISK3_RELEASE=true' "$directory/active-release.env"
  grep -Fxq 'FAIRBOORU_ART_RELEASE=false' "$directory/active-release.env"
  assert_absent -Eq '(Janny|WorkspaceRelay)\.verify!' "$directory/docker.log"
  assert_absent -q '^FAIRBOORU_DISK3_RELEASE=' "$directory/release.env"
  [ -s "$directory/compose-$revision.yml.storage.yml" ]
  assert_absent -Eq 'synthetic-(shared-google|secret-)' "$directory/deploy.log" "$directory/docker.log"

  # All candidate commands need the overlay. The previous sign-in-only
  # release must keep its original Compose configuration when stopped.
  awk -v probe="$probe" '
    /[.]candidate-release[.]env/ && !/ --file .* --file .*\.yml\.storage\.yml / { exit 1 }
    /[.]previous-release[.]env/ && /[.]storage[.]yml/ { exit 1 }
    /src=\/mnt\/disk3\/fairbooru\/state\/private,/ { prepared = NR }
    index($0, probe) { checked = NR }
    / stop app worker mediaproc web/ { stopped = NR }
    /setup-production$/ { migrated = NR }
    END { if (!(prepared && prepared < checked && checked < stopped && stopped < migrated)) exit 1 }
  ' "$directory/docker.log"

  printf 'Testing rollback with the previous local storage overlay...\n'
  : >"$directory/docker.log"
  : >"$directory/azure-secret-names.log"
  make_release "$directory" "$next" 5353535353535353535353535353535353535353535353535353535353535353
  printf 'FAIRBOORU_JANNY_ORIGIN=https://janny.example.test\n' >>"$directory/.env"
  if FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token \
    run_preflight development "$directory" "$next" >"$directory/invalid-origin.log" 2>&1; then
    printf 'Expected staged lead access to reject an unapproved origin.\n' >&2
    exit 1
  fi
  sed -i 's|https://janny.example.test|https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net|' "$directory/.env"
  if FAIRBOORU_TEST_FAIL_ART_PROBE=Janny FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token \
    run_deploy development "$directory" "$next" >"$directory/invalid-leads.log" 2>&1; then
    printf 'Expected failed Janny authentication to stop staged lead access.\n' >&2
    exit 1
  fi
  grep -Fq 'Janny.verify!()' "$directory/docker.log"
  assert_absent -Eq 'WorkspaceRelay\.verify!| stop |setup-production|synthetic-secret' "$directory/docker.log" "$directory/invalid-leads.log"
  : >"$directory/azure-secret-names.log"
  : >"$directory/docker.log"
  if FAIRBOORU_TEST_FAIL_CANDIDATE_UP=1 FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token \
    run_deploy development "$directory" "$next" >"$directory/rollback.log" 2>&1; then
    printf 'Expected a simulated application health failure with local storage.\n' >&2
    exit 1
  fi
  grep -Fxq 'fairbooru-development-janny-token' "$directory/azure-secret-names.log"
  [ "$(wc -l <"$directory/azure-secret-names.log")" -eq 8 ]
  assert_absent -Eq 'synthetic-(shared-google|secret-)' "$directory/rollback.log" "$directory/docker.log"
  grep -Fxq "FAIRBOORU_RELEASE_REVISION=$revision" "$directory/active-release.env"
  grep -Fq -- "--file $directory/compose-$revision.yml.storage.yml up " "$directory/docker.log"
}

make_art_release() {
  local directory=$1 target=$2 revision=$3 previous=6161616161616161616161616161616161616161
  make_inert_release "$directory" "$target" "$revision" FAIRBOORU_LOCAL_STORAGE
  sed -i -e 's/^SMTP_RELAY=.*/SMTP_RELAY=smtp-relay.gmail.com/' \
    -e 's/^MAILER_ADDRESS=.*/MAILER_ADDRESS=fairbooru@snowpity.org/' "$directory/.env"
  cat >>"$directory/.env" <<'EOF'
FAIRBOORU_ART_ACCESS=true
FAIRBOORU_WORKSPACE_RELAY=true
FAIRBOORU_JANNY_ORIGIN=https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net
EOF
  sed "s/$revision/$previous/" "$directory/release.env" >"$directory/active-release.env"
  printf 'FAIRBOORU_DISK3_RELEASE=true\nFAIRBOORU_ART_RELEASE=false\n' >>"$directory/active-release.env"
  printf 'previous compose\n' >"$directory/compose-$previous.yml"
  printf 'previous overlay\n' >"$directory/compose-$previous.yml.storage.yml"
}

test_art_preflight() {
  printf 'Testing Art access, relay and rollback configuration gates...\n'
  local directory scenario target optional revision=6262626262626262626262626262626262626262
  for scenario in production sign-in r2 invalid duplicate art-only relay-only sender port relay origin token legacy marker; do
    directory="$TMP/art-$scenario"
    target=development
    optional=janny-token
    [ "$scenario" != production ] || target=production
    make_art_release "$directory" "$target" "$revision"
    case "$scenario" in
      sign-in) printf 'FAIRBOORU_SIGN_IN_ONLY=true\n' >>"$directory/.env" ;;
      r2) sed -i '/^FAIRBOORU_LOCAL_STORAGE=/d' "$directory/.env" ;;
      invalid) sed -i 's/^FAIRBOORU_ART_ACCESS=true/FAIRBOORU_ART_ACCESS=yes/' "$directory/.env" ;;
      duplicate) printf 'FAIRBOORU_WORKSPACE_RELAY=true\n' >>"$directory/.env" ;;
      art-only) sed -i '/^FAIRBOORU_WORKSPACE_RELAY=/d' "$directory/.env" ;;
      relay-only) sed -i '/^FAIRBOORU_ART_ACCESS=/d' "$directory/.env" ;;
      sender) sed -i 's/^MAILER_ADDRESS=.*/MAILER_ADDRESS=other@example.test/' "$directory/.env" ;;
      port) sed -i 's/^SMTP_PORT=.*/SMTP_PORT=25/' "$directory/.env" ;;
      relay) sed -i 's/^SMTP_RELAY=.*/SMTP_RELAY=other.example.test/' "$directory/.env" ;;
      origin) sed -i 's|^FAIRBOORU_JANNY_ORIGIN=.*|FAIRBOORU_JANNY_ORIGIN=https://other.example.test|' "$directory/.env" ;;
      token) optional= ;;
      legacy) sed -i '/^FAIRBOORU_ART_RELEASE=/d' "$directory/active-release.env" ;;
      marker) printf 'FAIRBOORU_ART_RELEASE=true\n' >>"$directory/release.env" ;;
    esac
    if FAIRBOORU_PRODUCTION_ENABLED=true FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS="$optional" \
      run_preflight "$target" "$directory" "$revision" >"$directory/failure.log" 2>&1; then
      printf 'Expected Art access preflight to reject %s.\n' "$scenario" >&2
      exit 1
    fi
    [ ! -s "$directory/azure.log" ] && [ ! -s "$directory/docker.log" ]
  done
}

test_art_rollout() {
  printf 'Testing Art access with signed Janny checks and mandatory STARTTLS...\n'
  local directory="$TMP/art-access" revision=6363636363636363636363636363636363636363 probe
  local FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token
  make_art_release "$directory" development "$revision"
  run_preflight development "$directory" "$revision" >"$directory/preflight.log"
  cp "$directory/active-release.env" "$directory/original-release.env"

  if FAIRBOORU_TEST_MISSING_SECRET=janny-token \
    run_deploy development "$directory" "$revision" >"$directory/token-failure.log" 2>&1; then
    printf 'Expected Art access to require a real Key Vault Janny token.\n' >&2
    exit 1
  fi
  grep -Fq 'fairbooru-development-janny-token' "$directory/token-failure.log"
  assert_absent -Eq 'compose.* (pull|run|up|stop) ' "$directory/docker.log"

  for probe in Janny WorkspaceRelay; do
    : >"$directory/docker.log"
    if FAIRBOORU_TEST_FAIL_ART_PROBE="$probe" \
      run_deploy development "$directory" "$revision" >"$directory/failure.log" 2>&1; then
      printf 'Expected %s verification failure to stop rollout.\n' "$probe" >&2
      exit 1
    fi
    grep -Fq "$probe.verify!()" "$directory/docker.log"
    assert_absent -Eq ' stop |setup-production|synthetic-secret' "$directory/docker.log" "$directory/failure.log"
    cmp "$directory/active-release.env" "$directory/original-release.env"
  done

  : >"$directory/docker.log"
  if FAIRBOORU_TEST_FAIL_CANDIDATE_UP=1 \
    run_deploy development "$directory" "$revision" >"$directory/rollback.log" 2>&1; then
    printf 'Expected failure while activating Art access.\n' >&2
    exit 1
  fi
  grep -Fxq 'rollback art=false relay=mail.invalid' "$directory/docker.log"
  cmp "$directory/active-release.env" "$directory/original-release.env"

  : >"$directory/azure-secret-names.log"
  : >"$directory/docker.log"
  run_deploy development "$directory" "$revision" >"$directory/deploy.log" 2>&1
  grep -Fxq 'FAIRBOORU_ART_RELEASE=true' "$directory/active-release.env"
  grep -Fxq 'fairbooru-development-janny-token' "$directory/azure-secret-names.log"
  [ "$(wc -l <"$directory/azure-secret-names.log")" -eq 8 ]
  assert_absent -Eq 'smtp-|s3-' "$directory/azure-secret-names.log"
  assert_absent -Eq '^SMTP_(USERNAME|PASSWORD)=' "$directory/.secrets.env"
  assert_absent -Eq 'synthetic-secret' "$directory/deploy.log" "$directory/docker.log"

  # A failed deployment after opt-out must not resume an earlier invitation worker.
  directory="$TMP/art-deactivation"
  make_art_release "$directory" development "$revision"
  sed -i 's/^FAIRBOORU_ART_RELEASE=false/FAIRBOORU_ART_RELEASE=true/' "$directory/active-release.env"
  sed -i -e 's/^FAIRBOORU_ART_ACCESS=true/FAIRBOORU_ART_ACCESS=false/' \
    -e 's/^FAIRBOORU_WORKSPACE_RELAY=true/FAIRBOORU_WORKSPACE_RELAY=false/' \
    -e 's/^SMTP_RELAY=.*/SMTP_RELAY=mail.invalid/' "$directory/.env"
  if FAIRBOORU_TEST_FAIL_CANDIDATE_UP=1 \
    run_deploy development "$directory" "$revision" >"$directory/rollback.log" 2>&1; then
    printf 'Expected failure during the Art opt-out rollback test.\n' >&2
    exit 1
  fi
  grep -Fxq 'rollback art=false relay=mail.invalid' "$directory/docker.log"
  grep -Fq 'Janny.verify!()' "$directory/docker.log"
  assert_absent -Fq 'WorkspaceRelay.verify!' "$directory/docker.log"
}

test_art_preflight
test_art_rollout
test_sign_in_only_requests_exactly_seven_secrets
test_restricted_development_mode FAIRBOORU_SIGN_IN_ONLY run_deploy
test_restricted_development_mode FAIRBOORU_LOCAL_STORAGE run_preflight \
  invalid duplicate both replica host-marker artifact-marker token
test_sign_in_only_requires_google_secret
test_development_storage_upgrade
test_dev_and_production_are_separate
test_missing_secret_preserves_old_files
test_malformed_secret_fails_closed
test_placeholder_secret_fails_before_compose_mutation
test_optional_secrets_use_environment_prefix
test_shared_google_secret_for_both_targets
test_failed_upgrade_restores_previous_digest
test_shared_bucket_prefix_guards
test_invalid_r2_config_stops_before_up
test_host_secret_fallback_is_rejected
test_missing_oidc_identity_fails_before_external_access
test_key_vault_approval_gate_fails_before_login
test_vault_authorization_mode_is_verified_before_secret_download
test_rbac_mode_downloads_only_prefixed_names
test_key_vault_access_approval_fails_before_azure_or_docker
test_vault_authorization_mode_is_checked_before_secret_get
test_rbac_mode_checks_and_downloads_prefixed_secrets
test_unverified_caddy_route_fails_before_external_access
test_data_space_warning
test_data_space_gate
test_legacy_named_volumes_are_rejected
test_production_requires_protection_gate
printf 'Unraid deployment controller checks passed with synthetic Azure and Docker CLIs.\n'
