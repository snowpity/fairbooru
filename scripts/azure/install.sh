#!/usr/bin/env bash
# Initial install only. Caddy and both application releases stay gated.
set -euo pipefail
cd /opt/fairbooru
test -f /var/lib/fairbooru-bootstrap.complete
/usr/local/sbin/fairbooru-check-data
test -f /etc/fairbooru.json
python3 -B scripts/azure/network/vm.py install
docker pull node@sha256:a0b9bf06e4e6193cf7a0f58816cc935ff8c2a908f81e6f1a95432d679c54fbfd >/dev/null
caddy validate --config docker/azure/Caddyfile --adapter caddyfile
install -m 0644 docker/azure/Caddyfile /etc/caddy/Caddyfile
install -m 0644 scripts/azure/systemd/* /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now fairbooru-release.timer fairbooru-backup.timer
systemctl is-active --quiet fairbooru-meter.service
