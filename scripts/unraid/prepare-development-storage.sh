#!/usr/bin/env bash
set -Eeuo pipefail

# The self-hosted runner uses the host Docker daemon. Never copy the store's
# secrets into runner output, Compose environment, appdata or the checkout.
[[ ${1:-} == development && ${GITHUB_REF:-} == refs/heads/master ]] || exit 1
docker_bin=${DOCKER_BIN:-docker}
image=andrewgaul/s3proxy:4.2.0@sha256:2ea6a1178aecdfdda5caa2b37e10fc73c9359f066b4a0a3f8ff1efbac9634159
[[ $("$docker_bin" network inspect --format '{{.Internal}}' fairbooru-storage_default) == true ]] ||
  { printf 'Development storage network must be internal.\n' >&2; exit 1; }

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
