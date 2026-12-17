#!/usr/bin/env bash
# Run directly on Unraid, never inside either application stack.
set -Eeuo pipefail
umask 077
base=/mnt/disk3/fairbooru
dir=$base/bridge
store_net=fairbooru-storage_default
store_image=andrewgaul/s3proxy@sha256:2ea6a1178aecdfdda5caa2b37e10fc73c9359f066b4a0a3f8ff1efbac9634159
cli=mcr.microsoft.com/azure-cli@sha256:32a819682322c5479caff119b47bf5d74ee2c745f779220b719046560c37903a

check_store() {
  [[ $(findmnt -no FSTYPE --mountpoint /mnt/disk3) == xfs ]] || return 1
  [[ $(realpath -e "$dir") == "$dir" && $(stat -c %u:%a "$dir") == 0:700 ]] || return 1
  [[ $(realpath -e "$base/state/private") == "$base/state/private" ]] || return 1
  [[ $(findmnt -n -o TARGET --target "$dir") == /mnt/disk3 ]] || return 1
  [[ $(findmnt -n -o TARGET --target "$base/state") == /mnt/disk3 ]] || return 1
  local mounts
  mounts=$(findmnt -rn -o TARGET) || return 1
  [[ $mounts != *"$base/state/"* && $mounts != *"$dir/"* ]] || return 1
  local entry
  for entry in "$dir"/*; do
    [[ ! -L $entry ]] || return 1
  done
  [[ $(stat -c %u:%a "$base/state/private") == 0:700 ]] || return 1
  for key in identity credential; do
    local file=$base/state/private/$key
    [[ -f $file && ! -L $file && $(stat -c %u:%a "$file") == 0:600 ]] || return 1
  done
  [[ $(docker network inspect -f '{{.Internal}}' "$store_net") == true ]] || return 1
  store=$(docker ps --no-trunc --quiet --filter "network=$store_net" \
    --filter label=com.docker.compose.project=fairbooru-storage \
    --filter label=com.docker.compose.service=store --filter health=healthy) || return 1
  [[ $store =~ ^[a-f0-9]{64}$ ]] || return 1
  local expected actual
  expected=$(docker image inspect -f '{{.Id}}' "$store_image") || return 1
  actual=$(docker inspect -f '{{.Image}}{{range .Mounts}}{{println}}{{.Destination}}:{{.Type}}:{{.Source}}:{{.RW}}{{end}}' "$store") || return 1
  [[ $actual == "$expected"$'\n'"/state:bind:$base/state:true" ]] || return 1
  [[ $(docker inspect -f '{{len .NetworkSettings.Networks}}:{{len .HostConfig.PortBindings}}:{{.HostConfig.PublishAllPorts}}' "$store") == 1:0:false ]] || return 1
  store_ip=$(docker inspect -f '{{(index .NetworkSettings.Networks "fairbooru-storage_default").IPAddress}}' "$store") || return 1
  [[ $store_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
}

bridge() { bash ./bridge.sh crucible "$@"; }

inventory() {
  docker run --rm --pull never --read-only --log-driver none --cap-drop ALL \
    --security-opt no-new-privileges --network "container:$store" \
    --mount "type=bind,src=$base/state/private/identity,dst=/identity,readonly" \
    --mount "type=bind,src=$base/state/private/credential,dst=/credential,readonly" \
    --mount "type=bind,src=$dir/inventory.py,dst=/inventory.py,readonly" \
    --entrypoint python3 "$cli" -B /inventory.py "$store_ip"
}

upload_keys() {
  # The operator signs in locally. Only these two files enter the disposable
  # client. CLI state, normalized values and logs are discarded on exit.
  [[ -t 0 && -t 1 && $1 =~ ^kv-fb-dev-[a-z0-9]{13}$ ]] || return 1
  # shellcheck disable=SC2016
  docker run --rm -it --pull never --read-only --log-driver none --cap-drop ALL \
    --security-opt no-new-privileges --tmpfs /tmp:rw,nosuid,nodev,mode=0700 \
    --env HOME=/tmp --env AZURE_CONFIG_DIR=/tmp/azure --env AZURE_CORE_COLLECT_TELEMETRY=no \
    --mount "type=bind,src=$base/state/private/identity,dst=/identity,readonly" \
    --mount "type=bind,src=$base/state/private/credential,dst=/credential,readonly" \
    --entrypoint /usr/bin/bash "$cli" -ec '
      umask 077
      identity=$(cat /identity)
      credential=$(cat /credential)
      [[ $identity =~ ^[a-f0-9]{20}$ && $credential =~ ^[a-f0-9]{64}$ ]] || exit 1
      printf %s "$identity" >/tmp/identity
      printf %s "$credential" >/tmp/credential
      az login --use-device-code --output none
      for key in identity credential; do
        az keyvault secret set --vault-name "$1" --name "fairbooru-development-crucible-$key" \
          --file "/tmp/$key" --encoding utf-8 --only-show-errors --output none
      done
    ' upload "$1"
}

startup() {
  # Print a host trigger for review. Keep the waiting shell off the array
  # between attempts. Pin all code it will run unattended, including the
  # unprivileged relay. Never store peer addresses or keys in the trigger.
  local hashes
  hashes=$(sha256sum crucible.sh bridge.sh relay.cjs)
  cat <<'HEADER'
# BEGIN Fairbooru disk 3 bridge
(
  trap '' HUP
  cd / || exit 1
  while sleep 30; do
    [ "$(findmnt -no FSTYPE --mountpoint /mnt/disk3)" = xfs ] || continue
    (
      cd -P /mnt/disk3/fairbooru/bridge || exit 1
      [ "$(pwd -P)" = /mnt/disk3/fairbooru/bridge ] || exit 1
      [ "$(findmnt -no TARGET --target .)" = /mnt/disk3 ] || exit 1
      [ "$(stat -c %u:%a .)" = 0:700 ] || exit 1
      [ -f enabled ] && [ ! -L enabled ] || exit 1
      sha256sum --check --status - <<'FAIRBOORU_HASHES' || exit 1
HEADER
  printf '%s\n' "$hashes"
  cat <<'FOOTER'
FAIRBOORU_HASHES
      exec /bin/bash ./crucible.sh watch
    ) || :
  done
) </dev/null >/dev/null 2>&1 &
# END Fairbooru disk 3 bridge
FOOTER
}

watch_store() {
  # Hold the process lock for the lifetime of this exact store. A storage
  # restart or mount change requires a new successful preflight.
  [[ ! -L supervisor.lock && ! -L lease ]] || return 1
  exec 9>>supervisor.lock
  flock -n 9 || return 0
  # A deliberate stop may have raced a scheduled or manual launch.
  [[ -f enabled && ! -L enabled && -f peer && ! -L peer ]] || return 0
  local original=$store original_ip=$store_ip
  trap 'bridge stop' EXIT
  touch lease
  bridge start "$store_ip"
  while [[ -f enabled ]]; do
    sleep 5
    [[ -f enabled && . -ef $dir ]] || break
    check_store || exit 1
    [[ $store == "$original" && $store_ip == "$original_ip" ]] || exit 1
    [[ $(docker inspect -f '{{.State.Running}}' fairbooru-dev-bridge) == true ]] || exit 1
    touch lease
  done
}

resume() {
  [[ -f peer && -f enabled ]] || exit 1
  flock -n supervisor.lock true || { echo 'Bridge supervisor already running.'; return 0; }
  nohup bash ./crucible.sh watch </dev/null >/dev/null 2>&1 &
  printf 'Starting disk 3 bridge. Verify both ends with check.\n'
}

main() {
  [[ $EUID == 0 && $(realpath -e "$0") == "$dir/crucible.sh" ]] || exit 1
  # A watcher inherits the verified directory from resume or the host
  # trigger. Keep using that same directory for bridge.sh and its lock.
  if [[ ${1:-} != watch ]]; then cd -P -- "$dir"; fi
  [[ . -ef $dir && $(pwd -P) == "$dir" && $(stat -c %u:%a .) == 0:700 ]] || exit 1
  if [[ ${1:-} == stop ]]; then
    rm -f -- enabled
    bridge stop
    exit
  fi
  check_store || { printf 'Disk 3 or private S3Proxy verification failed.\n' >&2; exit 1; }
  case ${1:-} in
    keys) bridge keys ;;
    inventory) inventory ;;
    vault) upload_keys "${2:-}" ;;
    connect)
      [[ ${2:-} =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && ${3:-} =~ ^[A-Za-z0-9+/]{43}=$ ]] || exit 1
      flock -n supervisor.lock true || { echo 'Stop the existing bridge first.' >&2; exit 1; }
      if [[ ! -e peer ]]; then
        [[ $(inventory) == 0 ]] || { echo 'Fresh development requires a verified empty prefix.' >&2; exit 1; }
      fi
      printf '%s %s\n' "$3" "$2" >peer
      touch enabled
      resume ;;
    resume) resume ;;
    startup) startup ;;
    watch) watch_store ;;
    check) bridge check "$store_ip" ;;
    *) echo 'Usage: crucible.sh keys | inventory | vault DEVELOPMENT_VAULT | connect AZURE_IPV4 VM_PUBLIC_KEY | resume | startup | check | stop' >&2; exit 1 ;;
  esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
