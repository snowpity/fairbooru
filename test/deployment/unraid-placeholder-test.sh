#!/usr/bin/env bash
# Exercise the first deployment and handoff without contacting Docker or Azure.
set -euo pipefail

root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
script=$root/scripts/unraid/development-placeholder.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export GITHUB_ACTIONS=true GITHUB_REPOSITORY=snowpity/fairbooru
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/master FAIRBOORU_TARGET=development
export FAKE_LOG=$tmp/calls
export PATH="$tmp:$PATH"

cat >"$tmp/docker" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
id=$(printf '%064d' 1)
proxy=$(printf '%064d' 2)
printf '%s\n' "$1" >>"$FAKE_LOG"
case "$1" in
  ps)
    case "$*" in
      *'name=^/fairbooru-dev-placeholder$'*) if [[ -n ${EXISTING:-} ]]; then echo "$id"; fi ;;
      *"id=$id --filter label=org.fairbooru.placeholder=snowpity/fairbooru:development"*)
        if [[ ${EXISTING:-} == ours ]]; then echo "$id"; fi ;;
      *'label=com.docker.compose.project=fairbooru-dev --filter label=com.docker.compose.service=web'*)
        if [[ -n ${RELEASE:-} ]]; then echo 'real-web'; fi ;;
      *'network=bridge'*) echo "$proxy" ;;
      *) exit 2 ;;
    esac ;;
  create)
    [[ $* == *'--name fairbooru-dev-placeholder --label org.fairbooru.placeholder=snowpity/fairbooru:development'* ]]
    [[ $* == *'--publish 172.17.0.1:8091:8080'* && $* == *'--read-only'* ]]
    [[ $* != *'--mount'* && $* != *'--volume'* && $* != *'--env'* && $* != *' -v '* ]]
    [[ $* == *'id="fairbooru-dev-placeholder"'* && $* == *'caddy:2.11.9-alpine'* ]]
    echo "$id" ;;
  inspect) [[ $4 == "$id" ]]; echo "${RUNNING:-false}" ;;
  start) [[ $2 == "$id" ]] ;;
  exec)
    if [[ $2 == "$proxy" ]]; then
      [[ $* == *'wget -T 3 -qO- http://172.17.0.1:8091/' ]]
      [[ -z ${UNREACHABLE:-} ]] || exit 1
    else
      [[ $2 == "$id" && $* == *'wget -T 3 -qO- http://127.0.0.1:8080/' ]]
    fi
    echo '<main id="fairbooru-dev-placeholder">' ;;
  rm) [[ $* == "rm --force $id" ]] ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$tmp/docker"
[[ $(command -v docker) == "$tmp/docker" ]]

for flag in FAIRBOORU_TARGET=production GITHUB_REF=refs/heads/topic GITHUB_EVENT_NAME=pull_request \
  GITHUB_REPOSITORY=other/fairbooru GITHUB_ACTIONS=false; do
  if env "$flag" bash "$script" start 2>/dev/null; then exit 1; fi
done
[[ ! -f $FAKE_LOG ]]

bash "$script" start | grep -F 'Outer Caddy reached'
grep -Fxq create "$FAKE_LOG"
grep -Fxq start "$FAKE_LOG"

: >"$FAKE_LOG"
GITHUB_EVENT_NAME=workflow_dispatch EXISTING=ours RUNNING=true UNREACHABLE=1 \
  bash "$script" start | grep -F 'unverified'
RELEASE=1 bash "$script" start | grep -F 'Skipping'
for mode in start stop; do
  if EXISTING=unrelated bash "$script" "$mode" 2>/dev/null; then exit 1; fi
done
bash "$script" stop
if grep -Exq 'create|start|rm' "$FAKE_LOG"; then exit 1; fi

EXISTING=ours bash "$script" stop
grep -Fxq rm "$FAKE_LOG"
printf 'Development placeholder checks passed.\n'
