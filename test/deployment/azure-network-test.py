"""Offline checks. No Docker daemon, WireGuard interfaces or credentials required."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parents[2] / "scripts/azure/network"
sys.path.insert(0, str(HERE))
sys.dont_write_bytecode = True
import vm
import inventory


class MeterTests(unittest.TestCase):
    @patch.object(vm, "run")
    @patch.object(vm, "network")
    @patch.object(vm, "bridge", return_value="public-key")
    @patch.object(vm, "sample")
    @patch("builtins.print")
    def test_noninteractive_install_preserves_usage_and_prints_only_public_key(
            self, output, sample, bridge, network, run):
        with tempfile.TemporaryDirectory() as temp, patch.object(vm, "GUARD", Path(temp) / "guard"), \
                patch.object(vm, "KEYS", Path(temp) / "keys"):
            sample.return_value = vm.account(None, "2026-12", "a", 123)
            vm.install()
            checkpoint = vm.GUARD / "usage.json"
            self.assertTrue((vm.GUARD / "dev-storage-down").is_file())
            self.assertEqual(json.loads(checkpoint.read_text()), sample.return_value)
            vm.install()
            sample.assert_called_once_with(None)
            network.assert_called_with(create=True)
            bridge.assert_called_with("keys")
            self.assertEqual([call.args for call in output.call_args_list], [("public-key",)] * 2)
            run.assert_any_call("systemctl", "enable", "--now", vm.METER)
            checkpoint.unlink()
            with self.assertRaises(ValueError):
                vm.install()

    def test_cumulative_egress_reboots_and_first_sample_after_month_change(self):
        sample = vm.account(None, "2026-12", "a", 100)
        sample = vm.account(sample, "2026-12", "a", 170)
        self.assertEqual(sample["bytes"], 170)
        sample = vm.account(sample, "2026-12", "b", 190)
        self.assertEqual(sample["bytes"], 360)
        sample = vm.account(sample, "2026-12", "b", 10)
        self.assertEqual(sample["bytes"], 370)
        sample = vm.account(sample, "2027-01", "b", 15)
        self.assertEqual(sample["bytes"], 5)
        with self.assertRaises(ValueError):
            vm.account(sample, "2026-12", "b", 20)
        with self.assertRaises(ValueError):
            vm.account(dict(sample, bytes=-1), "2027-01", "b", 20)

    @patch.object(vm, "run")
    @patch("builtins.print")
    def test_warning_maintenance_reboot_and_rollover(self, messages, run):
        with tempfile.TemporaryDirectory() as temp, patch.object(vm, "GUARD", Path(temp)):
            marker = vm.GUARD / "maintenance"
            before = vm.account(None, "2026-12", "a", vm.WARN - 1)
            warning = vm.account(before, "2026-12", "a", vm.WARN)
            vm.enforce(before, warning)
            vm.enforce(warning, warning)
            messages.assert_called_once()
            self.assertIn("40 GiB", str(messages.call_args))
            self.assertFalse(marker.exists())
            capped = vm.account(warning, "2026-12", "a", vm.LIMIT)
            vm.enforce(warning, capped)
            self.assertTrue(marker.is_file())
            if os.name == "posix":
                self.assertEqual(marker.stat().st_mode & 0o777, 0o644)
            self.assertIn("udp sport 51820 drop", run.call_args.kwargs["stdin"])
            self.assertEqual(json.loads((vm.GUARD / "usage.json").read_text()), capped)
            rebooted = vm.account(capped, "2026-12", "b", 20)
            marker.unlink()
            vm.enforce(capped, rebooted, initial=True)
            self.assertTrue(marker.is_file())
            vm.enforce(rebooted, vm.account(rebooted, "2027-01", "b", 30))
            self.assertFalse(marker.exists())
            self.assertNotIn("udp sport 51820", run.call_args.kwargs["stdin"])

    @patch.object(vm, "run")
    def test_filters(self, run):
        vm.firewall(False)
        rules = run.call_args.kwargs["stdin"]
        self.assertNotIn("flush ruleset", rules)
        self.assertIn("ip daddr 169.254.169.254 drop", rules)
        self.assertIn("ip daddr 169.254.169.254 meta skuid != 0 drop", rules)
        self.assertIn('oifname "fbdevstore" drop', rules)
        self.assertIn('oifname "fbdevstore" iifname != "fbdevstore" drop', rules)
        self.assertIn('iifname "fbdevstore" oifname != "fbdevstore" drop', rules)


class BridgeTests(unittest.TestCase):
    @patch.object(inventory, "signed_list")
    def test_inventory_validates_the_prefix_and_follows_every_page(self, request):
        def page(keys, more=False, prefix=inventory.PREFIX):
            rows = "".join(f"<Contents><Key>{key}</Key></Contents>" for key in keys)
            return ElementTree.fromstring(
                '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<Name>fairbooru</Name><Prefix>{prefix}</Prefix><KeyCount>{len(keys)}</KeyCount>"
                f"<IsTruncated>{str(more).lower()}</IsTruncated>"
                f"<NextContinuationToken>next</NextContinuationToken>{rows}</ListBucketResult>"
            )

        request.return_value = page([])
        self.assertEqual(inventory.inventory("store"), 0)
        request.side_effect = [page(["fairbooru-dev/one"], True), page(["fairbooru-dev/two"])]
        self.assertEqual(inventory.inventory("store"), 2)
        request.assert_called_with("store", "next")
        for invalid in ([page([], prefix="other/")], [page(["other/file"])], [page([], True)] * 2):
            request.side_effect = invalid
            with self.assertRaises(ValueError):
                inventory.inventory("store")

    @patch.object(inventory.http.client, "HTTPConnection")
    @patch.object(Path, "read_text", side_effect=["a" * 20, "f" * 64])
    def test_inventory_is_signed_read_only_and_bounded(self, read, http):
        response = http.return_value.getresponse.return_value
        response.status = 200
        response.read.return_value = b"<ListBucketResult/>"
        inventory.signed_list("172.20.0.5", None)
        http.assert_called_once_with("172.20.0.5", 8080, timeout=10)
        call = http.return_value.request.call_args
        self.assertEqual(call.args, ("GET", "/fairbooru?list-type=2&prefix=fairbooru-dev%2F"))
        self.assertIn("/us-east-1/s3/aws4_request", call.kwargs["headers"]["authorization"])
        http.return_value.close.assert_called_once()

    @patch.object(vm, "network")
    @patch.object(vm, "run", return_value="true")
    @patch.object(vm, "bridge")
    def test_storage_loss_pauses_only_development_then_recovers(self, bridge, run, network):
        with tempfile.TemporaryDirectory() as temp, patch.object(vm, "GUARD", Path(temp)):
            marker = vm.GUARD / "dev-storage-down"
            manual = vm.GUARD / "dev-paused"
            manual.touch()
            observed = []

            def tick(_):
                observed.append(marker.exists())
                if len(observed) == 3:
                    raise StopIteration

            bridge.side_effect = [None, None, subprocess.TimeoutExpired("probe", 5), None]
            with patch.object(vm.time, "sleep", side_effect=tick), self.assertRaises(StopIteration):
                vm.supervise()
            self.assertEqual(observed, [False, True, False])
            self.assertTrue(manual.is_file())
            self.assertFalse((vm.GUARD / "maintenance").exists())

    @unittest.skipUnless(os.name == "posix", "runs in the Linux deployment job")
    def test_recent_handshake_and_bounded_private_bucket_probe(self):
        stub = r"""
keydir=$1
status=$2
age=$3
date() { echo 1000; }
stat() { echo 0:600; }
docker() {
  case "$*" in
    "network inspect"*) echo true:bridge ;;
    *State.Pid*) echo 101 ;;
    *IPAddress*) echo 172.18.0.2 ;;
    *) return 1 ;;
  esac
}
nsenter() {
  case "$*" in
    *peers) echo "$peer" ;;
    *allowed-ips) printf '%s\t10.253.45.2/32\n' "$peer" ;;
    *latest-handshakes) printf '%s\t%s\n' "$peer" "$((1000-age))" ;;
    *curl*"--head"*"--max-time 5"*"http://172.18.0.2:8080/fairbooru")
      [[ $status != timeout ]] || return 28
      echo "$status" ;;
    *) return 1 ;;
  esac
}
set -- azure check
"""
        script = (HERE / "bridge.sh").read_text().replace("keydir=/etc/fairbooru/wireguard", ":")
        with tempfile.TemporaryDirectory() as temp:
            (Path(temp) / "private").touch()
            (Path(temp) / "peer").write_text("a" * 43 + "=\n")
            for status, age, allowed in (("403", 10, True), ("401", 180, True), ("403", 181, False),
                                         ("200", 5, False), ("503", 5, False), ("timeout", 10, False)):
                with self.subTest(status=status, age=age):
                    result = subprocess.run(["bash", "-c", stub + script, "test", temp, status, str(age)])
                    self.assertEqual(result.returncode == 0, allowed)

    @patch.object(vm, "run")
    def test_only_development_phoenix_and_relay(self, run):
        net = {
            "Internal": True, "Driver": "bridge", "EnableIPv6": False,
            "Options": {"com.docker.network.bridge.name": "fbdevstore",
                        "com.docker.network.bridge.gateway_mode_ipv4": "isolated"},
            "Containers": {"1": {"Name": vm.RELAY}, "2": {"Name": "app"}, "3": {"Name": "worker"}},
        }
        run.side_effect = [vm.STORAGE, json.dumps([net]), "dev-bridge", "fairbooru-dev/app", "fairbooru-dev/worker"]
        vm.network(create=True)
        self.assertFalse(any("create" in call.args for call in run.call_args_list))
        for forbidden in ("fairbooru-prod/app", "fairbooru-dev/web", "unrelated/worker"):
            run.side_effect = [json.dumps([net]), "dev-bridge", forbidden]
            with self.assertRaises(ValueError):
                vm.network()
        for change in ({"Internal": False}, {"EnableIPv6": True}, {"Options": {}}):
            run.side_effect = [json.dumps([dict(net, **change)])]
            with self.assertRaises(ValueError):
                vm.network()

    def test_private_paths_and_scoped_vault_upload(self):
        bridge = (HERE / "bridge.sh").read_text()
        for forbidden in ("--publish", "--privileged", "--cap-add", "docker.sock", "0.0.0.0/0"):
            self.assertNotIn(forbidden, bridge)
        self.assertIn('--network-alias store', bridge)
        self.assertIn('allowed-ips "$peer_ip/32"', bridge)
        self.assertIn('ip link set "$link" netns "$pid"', bridge)
        self.assertIn('--sysctl net.ipv4.ip_forward=0', bridge)
        home = (HERE / "crucible.sh").read_text()
        self.assertIn("^kv-fb-dev-", home)
        self.assertIn('fairbooru-development-crucible-$key', home)
        self.assertIn('--file "/tmp/$key"', home)
        for forbidden in ("--value", "/mnt/user", "/mnt/cache", "appdata", "production"):
            self.assertNotIn(forbidden, home)

    store_stubs = r"""
findmnt() {
  case "$*" in
    *FSTYPE*) [[ $fault != unmounted ]] && echo xfs ;;
    *--target*) [[ $fault == cache ]] && echo /mnt/cache || echo /mnt/disk3 ;;
    *) echo /mnt/disk3; if [[ $fault == child ]]; then echo "$base/state/media"; fi ;;
  esac
}
stat() {
  if [[ $fault == unsafe ]]; then echo 99:777
  elif [[ -d $3 ]]; then echo 0:700
  else echo 0:600; fi
}
docker() {
  case "$*" in
    "network inspect"*) [[ $fault != external ]] && echo true ;;
    ps*) [[ $fault != unhealthy ]] && printf '%064d\n' 0 ;;
    "image inspect"*) echo pinned ;;
    *Mounts*) echo pinned; echo "/state:bind:$base/state:true"
              if [[ $fault == nested ]]; then echo /state/other:bind:/elsewhere:true; fi ;;
    *PortBindings*) [[ $fault != port ]] && echo 1:0:false ;;
    *IPAddress*) echo 172.20.0.5 ;;
    *) return 1 ;;
  esac
}
"""

    def create_store(self, base):
        (base / "bridge").mkdir()
        private = base / "state/private"
        private.mkdir(parents=True)
        for key in ("identity", "credential"):
            (private / key).touch()

    @unittest.skipUnless(os.name == "posix", "runs in the Linux deployment job")
    def test_disk_three_only_and_healthy_private_store(self):
        with tempfile.TemporaryDirectory() as temp:
            self.create_store(Path(temp))
            stub = self.store_stubs + r"""
source "$1"
base=$2
dir=$base/bridge
fault=$3
check_store || exit 1
"""
            for fault in ("", "unmounted", "cache", "child", "nested", "external", "unhealthy", "port"):
                with self.subTest(fault=fault):
                    result = subprocess.run(["bash", "-c", stub, "test", HERE / "crucible.sh", temp, fault])
                    self.assertEqual(result.returncode, int(bool(fault)))

    @unittest.skipUnless(os.name == "posix" and shutil.which("flock"), "requires Linux with util-linux flock")
    def test_crucible_host_trigger_waits_rechecks_recovers_and_respects_stop(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp).resolve()
            self.create_store(base)
            directory = base / "bridge"
            # Run the generated trigger and real watcher in a synthetic share.
            script = (HERE / "crucible.sh").read_text().replace("/mnt/disk3/fairbooru", str(base))
            (directory / "crucible.sh").write_text(script.replace("$EUID == 0", "$UID == $EUID"))
            (directory / "bridge.sh").write_text('echo "$2 $fault" >>events\n')
            for name in ("enabled", "peer", "relay.cjs"):
                (directory / name).touch()
            trigger = subprocess.check_output(["bash", "-c", "source ./crucible.sh; startup"],
                                              cwd=directory, text=True)
            subprocess.run(["sh", "-n"], input=trigger, text=True, check=True)
            stub = self.store_stubs + r"""
dir=$PWD
cycle=0
sleep() {
  if [[ $1 == 5 ]]; then
    # Simulate Docker going away, then a deliberate operator stop.
    case $fault in
      first) fault=unhealthy ;;
      recovered) rm enabled ;;
      *) exit 1 ;;
    esac
    return 0
  fi
  [[ $PWD == / ]] || exit 1
  ((cycle+=1))
  case $cycle in
    1) fault=unmounted ;;
    2) fault=cache ;;
    3) fault=unsafe ;;
    4) fault=changed; echo tampered >"$dir/relay.cjs" ;;
    5) fault=unhealthy; : >"$dir/relay.cjs" ;;
    6) fault=busy; exec 8>>"$dir/supervisor.lock"; flock -n 8 ;;
    7) fault=first; exec 8>&- ;;
    8) fault=recovered ;;
    9) fault=disabled ;;
    *) return 1 ;;
  esac
}
export fault
export -f findmnt stat docker sleep
"""
            subprocess.run(["bash", "-c", stub + trigger + "\nwait\n"], cwd=directory, check=True, timeout=8)
            self.assertTrue((directory / "events").exists(), "No supervisor acquired the lock")
            self.assertEqual((directory / "events").read_text().splitlines(),
                             ["start first", "stop unhealthy", "start recovered", "stop recovered"])
            self.assertFalse((directory / "enabled").exists())

    @unittest.skipUnless(os.name == "posix", "runs in the Linux deployment job")
    def test_crucible_checks_both_bound_files_before_moving_wireguard(self):
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp).resolve()
            (home / "mounts").mkdir()
            for name in ("private", "lease", "relay.cjs"):
                (home / name).touch()
            (home / "peer").write_text("a" * 43 + "= 192.0.2.5\n")
            script = (HERE / "bridge.sh").read_text().replace("/mnt/disk3/fairbooru/bridge", str(home))
            script = script.replace("/proc/$pid/root/", "mounts/")
            stub = r"""
stat() { [[ $3 == . ]] && echo 0:700 || echo 0:600; }
docker() {
  case "$*" in
    "network inspect"*) echo true:bridge ;;
    *State.Pid*) echo 101 ;;
    *Config.Labels*) echo dev-bridge ;;
    "image inspect"*|run*|stop*) return 0 ;;
    *) return 1 ;;
  esac
}
ip() { echo "$*"; }
wg() { [[ $* == *"private-key ./private"* ]]; }
nsenter() { :; }
set -- crucible start 172.20.0.5
"""
            for swapped in ("lease", "relay.cjs", None):
                with self.subTest(swapped=swapped):
                    for name in ("lease", "relay.cjs"):
                        target = home / "mounts" / name
                        target.unlink(missing_ok=True)
                        if swapped == name:
                            target.touch()
                        else:
                            os.link(home / name, target)
                    result = subprocess.run(["bash", "-c", stub + script, "./bridge.sh"],
                                            cwd=home, capture_output=True, text=True)
                    self.assertEqual(result.returncode == 0, swapped is None, result.stderr)
                    self.assertEqual("link add" in result.stdout, swapped is None)


if __name__ == "__main__":
    unittest.main()
