#!/usr/bin/env bash
set -Eeuo pipefail

# The self-hosted runner uses the host Docker daemon. Never copy the store's
# secrets into runner output, Compose environment, appdata or the checkout.
[[ ${1:-} == development && ${GITHUB_REF:-} == refs/heads/master ]] || exit 1
docker_bin=${DOCKER_BIN:-docker}
image=andrewgaul/s3proxy@sha256:2ea6a1178aecdfdda5caa2b37e10fc73c9359f066b4a0a3f8ff1efbac9634159
[[ $("$docker_bin" network inspect --format '{{.Internal}}' fairbooru-storage_default) == true ]] ||
  { printf 'Development storage network must be internal.\n' >&2; exit 1; }

# A signed write could also succeed on another disk or in a container layer.
# Verify the running store before delivering credentials or writing any data.
store=$("$docker_bin" ps --no-trunc --quiet --filter network=fairbooru-storage_default \
  --filter label=com.docker.compose.project=fairbooru-storage \
  --filter label=com.docker.compose.service=store --filter health=healthy)
[[ $store =~ ^[a-f0-9]{64}$ ]] ||
  { printf 'Expected one healthy development store.\n' >&2; exit 1; }
image_id=$("$docker_bin" image inspect --format '{{.Id}}' "$image")
mounts=$("$docker_bin" container inspect --format \
  '{{.Image}}{{range .Mounts}}{{println}}{{.Destination}}:{{.Type}}:{{.Source}}:{{.RW}}{{end}}' "$store")
[[ ${mounts%%$'\n'*} == "$image_id" ]] ||
  { printf 'Unexpected development storage image.\n' >&2; exit 1; }
if ! awk -F: '
  $1 == "/state" && $0 == "/state:bind:/mnt/disk3/fairbooru/state:true" { valid++ }
  $1 ~ /^\/state\// { nested++ }
  END { exit !(valid == 1 && !nested) }
' <<<"$mounts"; then
  printf 'Expected the development store to use only its disk 3 state bind.\n' >&2
  exit 1
fi

# The original keys are root-only. Only a read-only delivery directory
# under that same private directory is mounted by Phoenix (UID 1000).
# --mount fails if the original directory is missing. Never create it.
# shellcheck disable=SC2016
"$docker_bin" run --rm --pull never --network none --read-only --log-driver none \
  --cap-drop ALL --cap-add CHOWN --security-opt no-new-privileges \
  --mount type=bind,src=/mnt/disk3/fairbooru/state/private,dst=/keys \
  --entrypoint /bin/sh "$image" -ec '
    umask 077
    grep -q " /keys .* - xfs " /proc/self/mountinfo
    test "$(stat -c %u:%a /keys)" = 0:700
    test ! -L /keys/phoenix
    mkdir -p /keys/phoenix
    test "$(stat -c %u /keys/phoenix)" = 0
    chmod 711 /keys/phoenix
    for name in identity credential; do
      test -f "/keys/$name" && test ! -L "/keys/$name" || exit 1
      test "$(stat -c %u:%a "/keys/$name")" = 0:600
      tmp=$(mktemp /keys/phoenix/.delivery.XXXXXXXX)
      cat "/keys/$name" >"$tmp"
      chmod 400 "$tmp"
      chown 1000:1000 "$tmp"
      mv -fT "$tmp" "/keys/phoenix/$name"
    done
  '
