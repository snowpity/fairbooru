#!/usr/bin/env bash
# Called from the VM service or the guarded disk 3 supervisor. The WireGuard
# socket remains in the host namespace. Its plaintext side exists only inside
# a container with an internal Docker network and IP forwarding disabled.
set -Eeuo pipefail
umask 077
dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
image=node@sha256:a0b9bf06e4e6193cf7a0f58816cc935ff8c2a908f81e6f1a95432d679c54fbfd
name=fairbooru-dev-bridge
link=fbwg-dev
case ${1:-} in
  azure)
    keydir=/etc/fairbooru/wireguard
    network=fairbooru-dev-storage
    local_ip=10.253.45.1
    peer_ip=10.253.45.2
    options=(--network-alias store)
    wg_options=(listen-port 51820)
    ;;
  crucible)
    keydir=.
    network=fairbooru-storage_default
    local_ip=10.253.45.2
    peer_ip=10.253.45.1
    options=(--mount "type=bind,src=$dir/lease,dst=/lease,readonly")
    wg_options=()
    ;;
  *) exit 1 ;;
esac

home_directory() {
  [[ $dir == /mnt/disk3/fairbooru/bridge && . -ef $dir &&
     $(realpath -e "$dir") == "$dir" && $(stat -c '%u:%a' .) == 0:700 ]]
}

if [[ $1 == crucible && ${2:-} != stop ]]; then
  # Older supervisors use the absolute script path. The host trigger keeps
  # its verified working directory so parent renames cannot redirect key reads.
  if [[ $0 == /mnt/disk3/fairbooru/bridge/bridge.sh ]]; then cd -P -- "$dir"; fi
  home_directory
fi

stop() {
  local owner
  if owner=$(docker inspect --format '{{index .Config.Labels "org.fairbooru.role"}}' "$name" 2>/dev/null); then
    [[ $owner == dev-bridge ]] || exit 1
    docker stop -t 2 "$name" >/dev/null
  fi
}

case ${2:-} in
  stop) stop; exit ;;
  keys)
    [[ $(stat -c '%u:%a' "$keydir") == 0:700 && ! -L $keydir && ! -L $keydir/private ]] || exit 1
    if [[ ! -e $keydir/private ]]; then
      (set -C; wg genkey >"$keydir/private")
    fi
    [[ -f $keydir/private && $(stat -c '%u:%a' "$keydir/private") == 0:600 ]] || exit 1
    wg pubkey <"$keydir/private"
    exit ;;
  start|check) ;;
  *) exit 1 ;;
esac

[[ $(docker network inspect -f '{{.Internal}}:{{.Driver}}' "$network") == true:bridge ]] || exit 1
[[ -f $keydir/private && ! -L $keydir/private && $(stat -c '%u:%a' "$keydir/private") == 0:600 ]] || exit 1
read -r peer endpoint <"$keydir/peer"
[[ $peer =~ ^[A-Za-z0-9+/]{43}=$ ]] || exit 1
target=$peer_ip
if [[ $1 == crucible ]]; then
  [[ $endpoint =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && ${3:-} =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || exit 1
  target=$3
  peer_options=(endpoint "$endpoint:51820" persistent-keepalive 25)
else
  peer_options=()
fi

if [[ $2 == check ]]; then
  pid=$(docker inspect -f '{{.State.Pid}}' "$name")
  [[ $pid =~ ^[1-9][0-9]*$ ]] || exit 1
  [[ $(nsenter -t "$pid" -n wg show "$link" peers) == "$peer" ]] || exit 1
  [[ $(nsenter -t "$pid" -n wg show "$link" allowed-ips) == "$peer"$'\t'"$peer_ip/32" ]] || exit 1
  handshake=$(nsenter -t "$pid" -n wg show "$link" latest-handshakes)
  last=${handshake##*$'\t'}
  now=$(date +%s)
  [[ $last =~ ^[0-9]+$ ]] && (( last > 0 && last <= now && now - last <= 180 )) || exit 1
  if [[ $1 == azure ]]; then
    # Exercise both listeners using the relay's own network namespace. An
    # anonymous request to the private bucket must be rejected by S3Proxy.
    addr=$(docker inspect -f '{{(index .NetworkSettings.Networks "fairbooru-dev-storage").IPAddress}}' "$name")
    [[ $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || exit 1
    status=$(nsenter -t "$pid" -n curl -q --noproxy '*' --head --silent --connect-timeout 2 \
      --max-time 5 --output /dev/null --write-out '%{http_code}' -H 'Host: store:8080' \
      "http://$addr:8080/fairbooru")
    [[ $status == 401 || $status == 403 ]] || exit 1
  fi
  exit 0
fi

docker image inspect "$image" >/dev/null
stop
if [[ $1 == crucible ]]; then home_directory; fi
docker run -d --rm --name "$name" --label org.fairbooru.role=dev-bridge --pull never \
  --network "$network" "${options[@]}" --read-only --cap-drop ALL --user 65534:65534 \
  --security-opt no-new-privileges --log-driver none --memory 96m --pids-limit 64 \
  --sysctl net.ipv4.ip_forward=0 --sysctl net.ipv6.conf.all.forwarding=0 \
  --mount "type=bind,src=$dir/relay.cjs,dst=/relay.cjs,readonly" \
  --entrypoint node "$image" /relay.cjs "$1" "$target" >/dev/null
trap stop ERR
pid=$(docker inspect -f '{{.State.Pid}}' "$name")
[[ $pid =~ ^[1-9][0-9]*$ ]] || { stop; exit 1; }
if [[ $1 == crucible ]]; then
  # Docker resolves absolute bind sources. Confirm both device/inode pairs
  # before handing this namespace a tunnel, even if an ancestor was replaced.
  home_directory && [[ relay.cjs -ef /proc/$pid/root/relay.cjs && lease -ef /proc/$pid/root/lease ]] || { stop; exit 1; }
fi
ip link add "$link" type wireguard
trap 'ip link del "$link" 2>/dev/null || true; stop' ERR
wg set "$link" private-key "$keydir/private" "${wg_options[@]}" peer "$peer" allowed-ips "$peer_ip/32" "${peer_options[@]}"
ip link set "$link" netns "$pid"
trap stop ERR
nsenter -t "$pid" -n ip addr add "$local_ip/32" dev "$link"
nsenter -t "$pid" -n ip link set "$link" mtu 1380 up
nsenter -t "$pid" -n ip route add "$peer_ip/32" dev "$link"
