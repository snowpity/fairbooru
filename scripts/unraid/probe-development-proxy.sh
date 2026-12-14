#!/usr/bin/env bash
# Measure the direct peer seen by the first development web container. Keep
# the existing placeholder on 8091 throughout the probe.
set -euo pipefail

fail() {
  printf 'Fairbooru development proxy check: %s\n' "$1" >&2
  exit 1
}

[[ $# == 0 && ${GITHUB_ACTIONS:-} == true && ${GITHUB_REPOSITORY:-} == snowpity/fairbooru &&
   ${GITHUB_REF:-} == refs/heads/master && ${FAIRBOORU_TARGET:-} == development &&
   ${RUNNER_NAME:-} == fairbooru-dev &&
   ( ${GITHUB_EVENT_NAME:-} == push || ${GITHUB_EVENT_NAME:-} == workflow_dispatch ) ]] ||
  fail 'expected the trusted master development workflow on fairbooru-dev.'

dir=/mnt/user/appdata/fairbooru-dev
[[ ! -e $dir/active-release.env && ! -L $dir/active-release.env ]] ||
  fail 'the first-release probe cannot run against an active deployment.'
[[ -f $dir/.env && ! -L $dir/.env ]] || fail 'missing non-secret development settings.'
awk -F= '
  $1 == "FAIRBOORU_PRIVATE_SUBNET" { subnets++; if ($0 != "FAIRBOORU_PRIVATE_SUBNET=172.25.0.0/24") exit 1 }
  $1 == "FAIRBOORU_WEB_IP" { addresses++; if ($0 != "FAIRBOORU_WEB_IP=172.25.0.10") exit 1 }
  END { if (subnets != 1 || addresses != 1) exit 1 }
' "$dir/.env" || fail 'unexpected development subnet or web IP.'

networks=$(docker network ls --format '{{.Name}}')
project=$(docker network ls --filter label=com.docker.compose.project=fairbooru-dev --format '{{.ID}}')
[[ -z $project && $'\n'$networks$'\n' != *$'\nfairbooru-dev-private\n'* ]] ||
  fail 'the development network already exists.'

proxy=$(docker ps --no-trunc --filter 'name=^/[Cc]addy$' --filter network=bridge --format '{{.ID}}')
[[ $proxy =~ ^[0-9a-f]{64}$ ]] || fail 'expected exactly one running outer Caddy on bridge.'
outer=$(docker inspect --type container --format '{{with index .NetworkSettings.Networks "bridge"}}{{.IPAddress}} {{.Gateway}}{{end}}' "$proxy")
[[ $outer == '172.17.0.4 172.17.0.1' ]] || fail 'unexpected outer Caddy address or gateway.'

# Only IDs returned by this run's create operations are eligible for cleanup.
network=
container=
peer=
cleanup() {
  local status=$?
  trap - EXIT
  if [[ $container =~ ^[0-9a-f]{64}$ ]] && ! docker rm --force "$container" >/dev/null; then
    status=1
  fi
  if [[ $network =~ ^[0-9a-f]{64}$ ]] && ! docker network rm "$network" >/dev/null; then
    status=1
  fi
  if ((status == 0)); then
    printf '%s\n' "$peer"
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

label=org.fairbooru.probe=development
network=$(docker network create --driver bridge --label "$label" \
  --subnet 172.25.0.0/24 --gateway 172.25.0.1 fairbooru-dev-proxy-probe)
[[ $network =~ ^[0-9a-f]{64}$ ]] || fail 'invalid temporary network ID.'

config='{
  admin off
  persist_config off
}
:8080 {
  respond "{remote_host}"
}'
container=$(docker create --label "$label" --network "$network" --ip 172.25.0.10 \
  --publish 172.17.0.1::8080 --user 1000:1000 --read-only --cap-drop ALL \
  --security-opt no-new-privileges --tmpfs /tmp:rw,noexec,nosuid,nodev,size=1m,mode=1777 \
  --entrypoint /bin/sh caddy:2.11.9-alpine -ec \
  'printf "%s\n" "$1" >/tmp/Caddyfile; exec caddy run --config /tmp/Caddyfile --adapter caddyfile' sh "$config")
[[ $container =~ ^[0-9a-f]{64}$ ]] || fail 'invalid temporary container ID.'
docker start "$container" >/dev/null
address=$(docker port "$container" 8080/tcp)
if [[ ! $address =~ ^172\.17\.0\.1:([1-9][0-9]{4})$ ]] ||
  ((BASH_REMATCH[1] < 32768 || BASH_REMATCH[1] > 65535)); then
  fail 'expected a single high port on the private Docker gateway.'
fi

for attempt in {1..6}; do
  if peer=$(timeout 6 docker exec "$proxy" wget -Y off -T 3 -qO- "http://$address/"); then
    [[ $peer == 172.17.0.4 || $peer == 172.25.0.1 ]] || fail 'unexpected proxy peer.'
    exit 0
  fi
  [[ $attempt != 6 ]] || fail 'outer Caddy could not reach the development probe.'
  sleep 1
done
