#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fairbooru-deploy-test.XXXXXX")

case "$TMP" in
  "${TMPDIR:-/tmp}"/fairbooru-deploy-test.*) ;;
  *) printf 'Unexpected test directory.\n' >&2; exit 1 ;;
esac

cleanup() {
  rm -rf "$TMP"
}

trap cleanup EXIT

cat > "$TMP/fake-docker" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$FAIRBOORU_TEST_DOCKER_LOG"

case "$*" in
  *"ps -q app worker mediaproc web"*)
    exit 0
    ;;
  *"ps --status running --services"*)
    printf 'app\nworker\nmediaproc\nweb\n'
    exit 0
    ;;
  *"exec -T web wget -qO- http://127.0.0.1/sessions/new"*)
    printf 'href="/fairbooru/css/application.css" src="/fairbooru/js/archive.js"'
    exit 0
    ;;
  *"up -d --no-deps --force-recreate --wait --wait-timeout 240 app worker mediaproc web"*)
    case "$*" in
      *"compose-$FAIRBOORU_TEST_CANDIDATE_SHA.yml"*)
        if [ "${FAIRBOORU_TEST_FAIL_CANDIDATE_UP:-0}" = "1" ] &&
          [ ! -f "$FAIRBOORU_TEST_FAILED_MARKER" ]; then
          : > "$FAIRBOORU_TEST_FAILED_MARKER"
          exit 1
        fi
        ;;
    esac
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
EOF
chmod +x "$TMP/fake-docker"

make_env() {
  directory=$1
  mkdir -p "$directory"
  cat > "$directory/.env" <<'EOF'
FAIRBOORU_BASE_PATH=/fairbooru
APP_ORIGIN=https://marefairdev.org
SECRET_KEY_BASE=test-only-secret-key-base
GOOGLE_WORKSPACE_CLIENT_ID=test-only-client
GOOGLE_WORKSPACE_CLIENT_SECRET=test-only-secret
GOOGLE_WORKSPACE_REDIRECT_URI=https://marefairdev.org/fairbooru/auth/google/callback
GOOGLE_WORKSPACE_HOSTED_DOMAINS=workspace.example.test
DATABASE_URL=ecto://test:test-only-password@postgres/fairbooru_test
PGUSER=test
PGPASSWORD=test-only-password
PGDATABASE=fairbooru_test
ANONYMOUS_NAME_SALT=test-only
PASSWORD_PEPPER=test-only
OTP_SECRET_KEY=test-only
MAILER_ADDRESS=noreply@example.test
SMTP_RELAY=smtp.example.test
SMTP_USERNAME=test-only
SMTP_PASSWORD=test-only
SITE_DOMAINS=marefairdev.org
CDN_HOST=marefairdev.org
S3_REGION=auto
S3_SCHEME=https
S3_HOST=0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com
S3_PORT=443
S3_BUCKET=fairbooru-test
AWS_ACCESS_KEY_ID=test-only
AWS_SECRET_ACCESS_KEY=test-only
WEB_AWS_ACCESS_KEY_ID=test-only-read-only
WEB_AWS_SECRET_ACCESS_KEY=test-only-read-only
EOF
}

make_release() {
  directory=$1
  sha=$2
  digest=$3

  cat > "$directory/release.env" <<EOF
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:$digest
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:$digest
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:$digest
FAIRBOORU_RELEASE_REVISION=$sha
FAIRBOORU_BASE_PATH=/fairbooru
EOF
}

run_deploy() {
  directory=$1
  sha=$2
  release="$directory/release.env"

  FAIRBOORU_DEPLOY_TEST_MODE=1 \
    FAIRBOORU_TEST_DEPLOY_DIR="$directory" \
    FAIRBOORU_TEST_ENV_FILE="$directory/.env" \
    FAIRBOORU_TEST_DOCKER_BIN="$TMP/fake-docker" \
    FAIRBOORU_TEST_DOCKER_LOG="$directory/docker.log" \
    FAIRBOORU_TEST_CANDIDATE_SHA="$sha" \
    FAIRBOORU_TEST_FAILED_MARKER="$directory/failed-once" \
    GITHUB_REF=refs/heads/master \
    GITHUB_SHA="$sha" \
    sh "$ROOT/scripts/unraid/deploy.sh" development "$release"
}

test_first_deployment() {
  directory="$TMP/first"
  sha=1111111111111111111111111111111111111111
  make_env "$directory"
  make_release "$directory" "$sha" 0000000000000000000000000000000000000000000000000000000000000000
  : > "$directory/docker.log"

  run_deploy "$directory" "$sha" >/dev/null
  grep -qx "FAIRBOORU_RELEASE_REVISION=$sha" "$directory/active-release.env"
  test -f "$directory/compose.yml"
  test -f "$directory/compose-$sha.yml"
  grep -Fq 'image: ghcr.io/snowpity/fairbooru-app@sha256:0000000000000000000000000000000000000000000000000000000000000000' \
    "$directory/compose-$sha.yml"
  grep -Fq 'FAIRBOORU_BASE_PATH: /fairbooru' "$directory/compose-$sha.yml"
  grep -Fq 'S3_ENDPOINT:' "$directory/compose-$sha.yml"
  grep -Fq 'S3_HOST in the host .env' "$directory/compose-$sha.yml"
  grep -Fq 'WEB_AWS_ACCESS_KEY_ID' "$directory/compose-$sha.yml"
  if grep -Eq 's3proxy|files_data|^  files:' "$directory/compose-$sha.yml"; then
    printf 'Rendered Compose must use the private R2 endpoint, not local file storage.\n' >&2
    exit 1
  fi
  test "$(grep -c '/usr/local/bin/setup-production$' "$directory/docker.log")" -eq 1
  ! grep -Eq 'down -v|volume rm' "$directory/docker.log"
}

test_upgrade_rolls_back() {
  directory="$TMP/rollback"
  previous_sha=2222222222222222222222222222222222222222
  candidate_sha=3333333333333333333333333333333333333333
  make_env "$directory"
  make_release "$directory" "$candidate_sha" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  : > "$directory/docker.log"

  cat > "$directory/active-release.env" <<EOF
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
FAIRBOORU_RELEASE_REVISION=$previous_sha
FAIRBOORU_BASE_PATH=/fairbooru
EOF
  cp "$ROOT/docker/unraid/compose.yml" "$directory/compose-$previous_sha.yml"
  printf 'previous compose\n' > "$directory/compose.yml"

  if FAIRBOORU_TEST_FAIL_CANDIDATE_UP=1 run_deploy "$directory" "$candidate_sha" >/dev/null 2>&1; then
    printf 'Expected the simulated candidate health failure.\n' >&2
    exit 1
  fi

  grep -qx "FAIRBOORU_RELEASE_REVISION=$previous_sha" "$directory/active-release.env"
  grep -q 'up -d --no-deps --force-recreate --wait --wait-timeout 240 app worker mediaproc web' "$directory/docker.log"
  ! grep -Eq 'down -v|volume rm' "$directory/docker.log"
}

test_production_fails_closed() {
  directory="$TMP/production"
  sha=4444444444444444444444444444444444444444
  make_env "$directory"
  make_release "$directory" "$sha" cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc

  if GITHUB_REF=refs/heads/master GITHUB_SHA="$sha" \
    sh "$ROOT/scripts/unraid/deploy.sh" production "$directory/release.env" \
      >"$directory/production.log" 2>&1; then
    printf 'Expected the unconfigured production target to fail closed.\n' >&2
    exit 1
  fi

  grep -q 'Production is not configured' "$directory/production.log"
}

test_non_r2_storage_fails_closed() {
  directory="$TMP/non-r2"
  sha=5555555555555555555555555555555555555555
  make_env "$directory"
  make_release "$directory" "$sha" dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
  sed 's/^S3_HOST=.*/S3_HOST=files/' "$directory/.env" > "$directory/.env.invalid"
  mv "$directory/.env.invalid" "$directory/.env"

  if run_deploy "$directory" "$sha" >"$directory/storage.log" 2>&1; then
    printf 'Expected a non-R2 storage endpoint to fail closed.\n' >&2
    exit 1
  fi

  grep -q 'S3_HOST must use the private Cloudflare R2 account endpoint' "$directory/storage.log"
}

test_first_deployment
test_upgrade_rolls_back
test_production_fails_closed
test_non_r2_storage_fails_closed
printf 'Unraid deployment controller checks passed.\n'
