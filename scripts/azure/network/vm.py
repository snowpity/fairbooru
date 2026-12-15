#!/usr/bin/env python3
"""Install the VM traffic guard and the private development storage relay."""

import datetime
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
DATA = Path("/srv/fairbooru")
GUARD = DATA / "guard"
KEYS = Path("/etc/fairbooru/wireguard")
STORAGE = "fairbooru-dev-storage"
BRIDGE = "fbdevstore"
RELAY = "fairbooru-dev-bridge"
METER = "fairbooru-meter.service"
SERVICE = "fairbooru-bridge.service"
WARN = 40 * 1024**3
LIMIT = 50 * 1024**3


def run(*args, stdin=None):
    return subprocess.run(
        args, check=True, input=stdin, text=True, stdout=subprocess.PIPE, timeout=30
    ).stdout.strip()


def write(path, contents, mode=0o600):
    temp = path.with_suffix(".tmp")
    with temp.open("w") as output:
        output.write(contents)
        os.fchmod(output.fileno(), mode)
        output.flush()
        os.fsync(output.fileno())
    temp.replace(path)


def firewall(maintenance):
    # One atomic transaction. Preserve Docker, nftables.service and operator rules.
    # Azure's VM agent and host vault client run as root. No workload uses host
    # networking. WireGuard's outer socket stays on the host, even after netns move.
    cap = "udp sport 51820 drop" if maintenance else ""
    run("nft", "-f", "-", stdin=f"""
add table inet fairbooru
delete table inet fairbooru
table inet fairbooru {{
  chain output {{
    type filter hook output priority -10; policy accept;
    ip daddr 169.254.169.254 meta skuid != 0 drop
    oifname "{BRIDGE}" drop
    {cap}
  }}
  chain forward {{
    type filter hook forward priority -10; policy accept;
    ip daddr 169.254.169.254 drop
    oifname "{BRIDGE}" iifname != "{BRIDGE}" drop
    iifname "{BRIDGE}" oifname != "{BRIDGE}" drop
  }}
}}
""")


def account(previous, month, boot, counter):
    """Charge VM egress across restarts. Conservatively charge a rollover sample."""
    if type(counter) is not int or counter < 0:
        raise ValueError("invalid transmit counter")
    if previous is None:
        total = counter
    else:
        if (not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", previous["month"])
                or month < previous["month"] or not previous["boot"]
                or any(type(previous[k]) is not int or previous[k] < 0
                       for k in ("counter", "bytes"))):
            raise ValueError("invalid checkpoint or clock rollback")
        same_counter = boot == previous["boot"] and counter >= previous["counter"]
        delta = counter - previous["counter"] if same_counter else counter
        total = delta + (previous["bytes"] if previous["month"] == month else 0)
    return {"month": month, "boot": boot, "counter": counter, "bytes": total}


def sample(previous):
    # The template gives the VM one egress NIC. Count the outer WG packets once,
    # together with both sites, background jobs, package downloads and other egress.
    devices = {row["dev"] for row in json.loads(run("ip", "-j", "route", "show", "default"))}
    if len(devices) != 1:
        raise ValueError("expected a single VM egress interface")
    device = devices.pop()
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip() + "/" + device
    counter = int(Path(f"/sys/class/net/{device}/statistics/tx_bytes").read_text())
    month = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m")
    return account(previous, month, boot, counter)


def enforce(previous, current, initial=False):
    capped = current["bytes"] >= LIMIT
    was_capped = previous is not None and previous["bytes"] >= LIMIT
    if current["bytes"] >= WARN and (
            initial or previous is None or previous["month"] != current["month"]
            or previous["bytes"] < WARN):
        print("<4>Fairbooru VM outbound usage reached 40 GiB this UTC month", flush=True)
    marker = GUARD / "maintenance"
    if capped and (initial or not marker.exists()):
        write(marker, "Monthly outbound allowance exhausted\n", 0o644)
        print("<3>50 GiB reached. Both sites are in maintenance.", flush=True)
    if initial or capped != was_capped:
        firewall(capped)
    write(GUARD / "usage.json", json.dumps(current) + "\n", 0o644)
    if not capped:
        marker.unlink(missing_ok=True)


def meter():
    previous = json.loads((GUARD / "usage.json").read_text())
    if not isinstance(previous, dict):
        raise ValueError("missing usage checkpoint")
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
        address = os.environ["NOTIFY_SOCKET"]
        notify.connect("\0" + address[1:] if address.startswith("@") else address)
        initial = True
        while True:
            current = sample(previous)
            enforce(previous, current, initial)
            notify.send(b"READY=1\nWATCHDOG=1" if initial else b"WATCHDOG=1")
            previous, initial = current, False
            time.sleep(5)


def network(create=False):
    options = {
        "com.docker.network.bridge.name": BRIDGE,
        "com.docker.network.bridge.gateway_mode_ipv4": "isolated",
    }
    if create and STORAGE not in run("docker", "network", "ls", "--format", "{{.Name}}").splitlines():
        run("docker", "network", "create", "--driver", "bridge", "--internal",
            "--opt", f"com.docker.network.bridge.name={BRIDGE}",
            "--opt", "com.docker.network.bridge.gateway_mode_ipv4=isolated", STORAGE)
    net, = json.loads(run("docker", "network", "inspect", STORAGE))
    if (not net["Internal"] or net["Driver"] != "bridge" or net["EnableIPv6"]
            or not options.items() <= net["Options"].items()):
        raise ValueError("unsafe development storage network")
    for cid, endpoint in net["Containers"].items():
        if endpoint["Name"] == RELAY:
            role = run("docker", "inspect", "-f", '{{index .Config.Labels "org.fairbooru.role"}}', cid)
            if role != "dev-bridge":
                raise ValueError("unexpected storage relay owner")
        else:
            label = run("docker", "inspect", "-f",
                        '{{index .Config.Labels "com.docker.compose.project"}}/'
                        '{{index .Config.Labels "com.docker.compose.service"}}', cid)
            if label not in {"fairbooru-dev/app", "fairbooru-dev/worker"}:
                raise ValueError("unexpected development storage network member")


def bridge(action):
    return run("bash", HERE / "bridge.sh", "azure", action)


def storage_gate(healthy):
    marker = GUARD / "dev-storage-down"
    if healthy:
        marker.unlink(missing_ok=True)
    elif not marker.exists():
        write(marker, "Development storage unavailable\n", 0o644)


def supervise():
    storage_gate(False)
    network(create=True)
    bridge("start")
    while True:
        try:
            bridge("check")
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            storage_gate(False)
            if run("docker", "inspect", "-f", "{{.State.Running}}", RELAY) != "true":
                raise
        else:
            storage_gate(True)
        time.sleep(15)


def install():
    first = not GUARD.exists()
    GUARD.mkdir(mode=0o755, exist_ok=True)
    GUARD.chmod(0o755)
    KEYS.mkdir(mode=0o700, parents=True, exist_ok=True)
    if first:
        storage_gate(False)
        write(GUARD / "usage.json", json.dumps(sample(None)) + "\n", 0o644)
    elif not (GUARD / "usage.json").is_file():
        raise ValueError("restore the missing usage checkpoint before continuing")
    for service in (METER, SERVICE):
        run("install", "-m", "0644", HERE / service, "/etc/systemd/system/")
    run("systemctl", "daemon-reload")
    run("systemctl", "enable", "--now", METER)
    run("systemctl", "is-active", "--quiet", METER)
    network(create=True)
    print(bridge("keys"))


def main(args):
    if os.geteuid() != 0 or not DATA.is_mount() or DATA.is_symlink():
        raise ValueError("requires root and the Fairbooru data disk")
    os.umask(0o077)
    run("/usr/local/sbin/fairbooru-check-data")
    if args == ["install"]:
        install()
    elif args == ["meter"]:
        try:
            meter()
        except Exception:
            write(GUARD / "maintenance", "Traffic guard unavailable\n", 0o644)
            firewall(True)
            raise
    elif args == ["restore"]:
        supervise()
    elif len(args) == 2 and args[0] == "connect" and re.fullmatch(r"[A-Za-z0-9+/]{43}=", args[1]):
        run("systemctl", "is-active", "--quiet", METER)
        network()
        write(KEYS / "peer", args[1] + "\n")
        run("systemctl", "enable", SERVICE)
        run("systemctl", "restart", SERVICE)
    elif args == ["check"]:
        run("systemctl", "is-active", "--quiet", METER)
        run("systemctl", "is-active", "--quiet", SERVICE)
        if (GUARD / "maintenance").exists():
            raise ValueError("traffic guard is in maintenance")
        run("nft", "list", "table", "inet", "fairbooru")
        network()
        bridge("check")
        if (GUARD / "dev-storage-down").exists():
            raise ValueError("awaiting successful periodic storage probe")
        print("Traffic guard active and development storage peer connected")
    else:
        raise ValueError("usage: vm.py install | connect CRUCIBLE_PUBLIC_KEY | check")


if __name__ == "__main__":
    main(sys.argv[1:])
