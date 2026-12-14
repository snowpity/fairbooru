#!/usr/bin/env bash
# Exercise the actual Caddy matchers and rewrites with an offline fixture
# filesystem in place of the S3 plugin. No storage credentials or network.
set -Eeuo pipefail
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
fixture=$(mktemp)
trap 'rm -f "$fixture"' EXIT
sed -e '/filesystem philomena s3 {/,/^[[:space:]]*}$/d' \
  -e 's|fs philomena$|root /bucket|' "$root/docker/unraid/Caddyfile" >"$fixture"

for target in fairbooru-dev fairbooru-prod; do
  docker run --rm -i --network none --add-host app:127.0.0.1 \
    --mount "type=bind,src=$fixture,dst=/etc/caddy/Caddyfile,readonly" \
    -e FAIRBOORU_CADDY_TRUSTED_IP=127.0.0.1 -e FAIRBOORU_OBJECT_PREFIX="$target" \
    --entrypoint /bin/sh caddy:2.11.9-alpine -eu <<'EOF'
for prefix in fairbooru-dev fairbooru-prod; do
  for tree in avatars adverts badges tags images; do
    mkdir -p "/bucket/$prefix/$tree/2026"
    echo "$prefix/$tree" >"/bucket/$prefix/$tree/2026/test.png"
  done
done
mkdir -p /bucket/avatars
echo legacy >/bucket/avatars/legacy.png
caddy start --config /etc/caddy/Caddyfile

for mapping in avatars:avatars spns:adverts badge-img:badges tag-img:tags; do
  actual=$(wget -qO- "http://127.0.0.1/${mapping%:*}/2026/test.png")
  test "$actual" = "$FAIRBOORU_OBJECT_PREFIX/${mapping#*:}"
done
for path in avatars/legacy.png images/2026/test.png img/2026/test.png \
    fairbooru-dev/images/2026/test.png fairbooru-prod/avatars/2026/test.png \
    avatars/%2e%2e/images/2026/test.png; do
  if wget -qO- "http://127.0.0.1/$path" >/dev/null; then
    echo "Unexpected direct access to $path" >&2
    exit 1
  fi
done
EOF
done
printf 'Caddy served only public asset paths for the selected target.\n'
