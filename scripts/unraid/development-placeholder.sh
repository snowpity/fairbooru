#!/usr/bin/env bash
# A static development landing page for the first rollout. No application
# secrets, host volumes, or changes to the existing reverse proxy are needed.
set -euo pipefail

fail() {
  printf 'Fairbooru development placeholder: %s\n' "$1" >&2
  exit 1
}

[[ $# == 1 && ( $1 == start || $1 == stop ) ]] || fail 'expected start or stop.'
[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REPOSITORY:-} == snowpity/fairbooru &&
   ${GITHUB_REF:-} == refs/heads/master && ${FAIRBOORU_TARGET:-} == development &&
   ( ${GITHUB_EVENT_NAME:-} == push || ${GITHUB_EVENT_NAME:-} == workflow_dispatch ) ]] ||
  fail 'only the trusted development deployment on master may manage this page.'

name=fairbooru-dev-placeholder
owner='org.fairbooru.placeholder=snowpity/fairbooru:development'
image=caddy:2.11.9-alpine
address=172.17.0.1:8091
marker='id="fairbooru-dev-placeholder"'

# Always act on the immutable ID, never a name that could be reused by another
# container between discovery and handoff.
id=$(docker ps -a --no-trunc --filter "name=^/$name$" --format '{{.ID}}')
if [[ -n $id ]]; then
  [[ $id =~ ^[0-9a-f]{64}$ ]] || fail 'could not identify a unique placeholder.'
  owned=$(docker ps -a --no-trunc --filter "id=$id" --filter "label=$owner" --format '{{.ID}}')
  [[ $owned == "$id" ]] || fail 'container name already in use. Nothing was changed.'
fi

if [[ $1 == stop ]]; then
  if [[ -n $id ]]; then
    docker rm --force "$id" >/dev/null
    printf 'Development placeholder removed for application handoff.\n'
  fi
  exit 0
fi

web=$(docker ps -a --filter label=com.docker.compose.project=fairbooru-dev \
  --filter label=com.docker.compose.service=web --format '{{.ID}}')
if [[ -e /mnt/user/appdata/fairbooru-dev/active-release.env || -n $web ]]; then
  printf 'Existing development release found. Skipping the placeholder.\n'
  exit 0
fi

if [[ -z $id ]]; then
  page=$(cat <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fairbooru · Mare Fair art archive</title>
<style>
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:grid;place-items:center;padding:1.5rem;background:#f8f4e9;color:#233a44;font:1.1rem/1.5 system-ui,sans-serif}
main{width:min(100%,36rem);padding:clamp(1.6rem,6vw,3.4rem);background:#fffdf7;border:2px solid;border-radius:1.5rem;box-shadow:.45rem .45rem #95d6c2}
svg{width:6rem;display:block;margin-bottom:2.4rem}
small{color:#236958;letter-spacing:.13em;font-size:.75rem;font-weight:750;text-transform:uppercase}
h1{font:700 clamp(2.7rem,10vw,4.7rem)/1 Georgia,serif;margin:.6rem 0 1rem;letter-spacing:-.055em}
p{margin:0;max-width:25rem}
</style>
</head>
<body>
<main id="fairbooru-dev-placeholder">
<svg viewBox="0 0 96 72" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="3" stroke-linejoin="round">
<rect x="8" y="10" width="66" height="50" rx="6" transform="rotate(-9 41 35)" fill="#f6bf87"/>
<rect x="20" y="16" width="68" height="50" rx="6" fill="#fffdf7"/>
<circle cx="67" cy="32" r="7" fill="#f6bf87"/>
<path d="M28 57l18-23 12 16 9-7 13 14z" fill="#95d6c2"/>
</svg>
<small>Mare Fair · Development</small>
<h1>Fairbooru</h1>
<p>We’re getting the art archive ready. Please check back soon.</p>
</main>
</body>
</html>
HTML
)
  config=$(cat <<'CADDY'
{
  admin off
  persist_config off
}
:8080 {
  root * /tmp/site
  header Cache-Control "no-store"
  header X-Content-Type-Options "nosniff"
  header Content-Security-Policy "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'"
  file_server
}
CADDY
)
  entrypoint=$(cat <<'START'
mkdir -p /tmp/site
printf '%s' "$1" > /tmp/site/index.html
printf '%s\n' "$2" > /tmp/Caddyfile
exec caddy run --adapter caddyfile --config /tmp/Caddyfile
START
)
  # Only static, public text goes into Docker's command arguments. The page
  # lives on tmpfs and the unprivileged server has a read-only root filesystem.
  id=$(docker create --name "$name" --label "$owner" --restart unless-stopped \
    --publish "$address:8080" --user 1000:1000 --read-only --cap-drop ALL \
    --security-opt no-new-privileges --tmpfs /tmp:rw,noexec,nosuid,nodev,size=1m,mode=1777 \
    --entrypoint /bin/sh "$image" -ec "$entrypoint" sh "$page" "$config")
  [[ $id =~ ^[0-9a-f]{64}$ ]] || fail 'unexpected container ID.'
fi

if [[ $(docker inspect --format '{{.State.Running}}' "$id") != true ]]; then
  docker start "$id" >/dev/null || fail 'could not start on the development gateway port.'
fi

probe() {
  local html
  html=$(docker exec "$1" wget -T 3 -qO- "$2" 2>/dev/null) || return 1
  [[ $html == *"$marker"* ]]
}

for attempt in {1..10}; do
  if probe "$id" http://127.0.0.1:8080/; then
    break
  fi
  [[ $attempt != 10 ]] || fail 'the development page did not pass its HTTP check.'
  sleep 1
done
printf 'Development placeholder is serving the static page. The archive is not running yet.\n'

# A missing client in the outer proxy is not a failure of the static page.
# This probe never sets the separate application reachability gate.
proxy=$(docker ps --no-trunc --filter 'name=^/[Cc]addy$' --filter network=bridge --format '{{.ID}}')
if [[ $proxy =~ ^[0-9a-f]{64}$ ]] && probe "$proxy" "http://$address/"; then
  printf 'Outer Caddy reached the development page through the host gateway.\n'
else
  printf '::warning::Outer Caddy access to the development page is unverified.\n'
fi
