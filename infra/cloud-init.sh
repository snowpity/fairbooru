#!/usr/bin/env bash
# Azure customData for a fresh Ubuntu 24.04 host. No application credentials or source.
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive

fail() {
  printf 'Fairbooru bootstrap failed: %s\n' "$1" >&2
  exit 1
}

if [ -f /var/lib/fairbooru-bootstrap.complete ]; then
  exec /usr/local/sbin/fairbooru-check-data
fi

# Administration uses Azure Run Command, including from inside the virtual network.
systemctl mask --now ssh.socket ssh.service

device=/dev/disk/azure/scsi1/lun0
data=/srv/fairbooru
for _ in {1..60}; do
  [ -b "$device" ] && break
  sleep 2
done
[ -b "$device" ] || fail 'LUN 0 is missing.'
[ "$(lsblk -nro TYPE "$device")" = disk ] || fail 'Unexpected partitions or device type.'
[ "$(blockdev --getsize64 "$device")" = 68719476736 ] || fail 'Expected the 64 GiB data disk.'
[ ! -L "$data" ] || fail 'Unexpected mount directory link.'

existing=$(awk '$2 == "/srv/fairbooru" {print $1}' /etc/fstab)
signatures=$(wipefs --no-act --noheadings --output TYPE "$device")
if [ -z "$signatures" ]; then
  [ -z "$existing" ] || fail 'A configured disk has lost its signature.'
  [ -z "$(lsblk -nro MOUNTPOINTS "$device")" ] || fail 'Unexpected mounted device.'
  mkfs.ext4 -L fairbooru-data "$device"
elif [ "$signatures" != ext4 ]; then
  fail 'Unrecognized disk signature.'
fi

[ "$(blkid -s LABEL -o value "$device")" = fairbooru-data ] || fail 'Unexpected volume label.'
uuid=$(blkid -s UUID -o value "$device")
[ -n "$uuid" ] || fail 'Missing data disk UUID.'
if [ -z "$existing" ]; then
  printf 'UUID=%s /srv/fairbooru ext4 defaults,nofail,x-systemd.device-timeout=60s 0 2\n' \
    "$uuid" >> /etc/fstab
elif [ "$existing" != "UUID=$uuid" ]; then
  fail 'The data disk UUID changed.'
fi

mkdir -p "$data"
systemctl daemon-reload
mountpoint -q "$data" || mount "$data"
cat >/usr/local/sbin/fairbooru-check-data <<'CHECK'
#!/bin/sh
set -eu
device=/dev/disk/azure/scsi1/lun0
[ -b "$device" ]
[ "$(blkid -s LABEL -o value "$device")" = fairbooru-data ]
[ "$(findmnt -nro UUID --mountpoint /srv/fairbooru)" = "$(blkid -s UUID -o value "$device")" ]
[ "$(findmnt -nro UUID --mountpoint /srv/fairbooru)" = "$(cat /etc/fairbooru-disk-uuid)" ]
CHECK
printf '%s\n' "$uuid" >/etc/fairbooru-disk-uuid
chmod 0755 /usr/local/sbin/fairbooru-check-data
/usr/local/sbin/fairbooru-check-data
chmod 0711 "$data"
install -d -m 0711 /opt/fairbooru
install -d -m 0700 "$data/docker" "$data/containerd" /etc/fairbooru

# Docker 29 also stores image layers under /var/lib/containerd.
mkdir -p /var/lib/containerd
if ! grep -q '^/srv/fairbooru/containerd /var/lib/containerd ' /etc/fstab; then
  printf '/srv/fairbooru/containerd /var/lib/containerd none bind,nofail,x-systemd.requires-mounts-for=/srv/fairbooru 0 0\n' >> /etc/fstab
fi
systemctl daemon-reload
mountpoint -q /var/lib/containerd || mount /var/lib/containerd
[ "$data/containerd" -ef /var/lib/containerd ] || fail 'Unexpected containerd mount.'
for unit in docker containerd; do
  mkdir -p "/etc/systemd/system/$unit.service.d"
  cat >"/etc/systemd/system/$unit.service.d/data.conf" <<'UNIT'
[Unit]
RequiresMountsFor=/srv/fairbooru /var/lib/containerd

[Service]
ExecStartPre=/usr/local/sbin/fairbooru-check-data
ExecStartPre=/usr/bin/test /srv/fairbooru/containerd -ef /var/lib/containerd
UNIT
done
mkdir -p /etc/docker
cat >/etc/docker/daemon.json <<'JSON'
{
  "data-root": "/srv/fairbooru/docker",
  "log-driver": "json-file",
  "log-opts": {"max-size": "20m", "max-file": "3"}
}
JSON
printf 'vm.max_map_count=262144\n' >/etc/sysctl.d/99-fairbooru-opensearch.conf
sysctl -p /etc/sysctl.d/99-fairbooru-opensearch.conf

apt-get -o Acquire::Retries=3 update
apt-get install -y ca-certificates curl gnupg jq e2fsprogs util-linux unattended-upgrades \
  age git iproute2 nftables openssl python3 skopeo socat wireguard-tools
install -d -m 0755 /etc/apt/keyrings
curl --retry 3 -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
printf '%s\n' 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable' \
  >/etc/apt/sources.list.d/docker.list
curl --retry 3 -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key \
  | gpg --batch --yes --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl --retry 3 -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt \
  -o /etc/apt/sources.list.d/caddy-stable.list
chmod 0644 /etc/apt/keyrings/docker.asc /usr/share/keyrings/caddy-stable-archive-keyring.gpg
apt-get -o Acquire::Retries=3 update

# Leave the public listener off until the operator installs the reviewed routing rules.
systemctl mask --runtime caddy.service
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin caddy
systemctl unmask --runtime caddy.service
systemctl disable --now caddy.service
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer docker.service
compose_version=$(docker compose version --short | sed 's/^v//')
dpkg --compare-versions "$compose_version" ge 2.30.0 || fail 'Docker Compose 2.30 or later is required.'
[ "$(docker info --format '{{.DockerRootDir}}')" = "$data/docker" ] || fail 'Wrong Docker root.'
touch /var/lib/fairbooru-bootstrap.complete
