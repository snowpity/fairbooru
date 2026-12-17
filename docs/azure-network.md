# Development storage and VM traffic limits

Azure development uses the existing private `fairbooru` bucket and `fairbooru-dev/` keys on Crucible disk 3. No objects move during this setup. Production needs its own approved store. It has no membership in the development storage network and no fallback to Crucible.

## Access path

1. Only development `app` and `worker` join the internal `fairbooru-dev-storage` bridge alongside the relay. They talk to `http://store:8080` with the existing signed S3 requests.
2. The Azure relay accepts TCP on its private Docker address. It connects only to `10.253.45.2:8080` over WireGuard. The Crucible relay accepts only `10.253.45.1` on that tunnel and connects only to the verified S3Proxy container on `fairbooru-storage_default`. Neither publishes a port.
3. Each host creates the WireGuard interface, then moves it into a relay network namespace. The encrypted UDP socket stays on the host. The plaintext route covers only the opposite peer's single address. Both relay containers run unprivileged with read-only filesystems, forwarding off, no Docker socket, no private key mount and no S3 credentials.
4. Crucible initiates outbound UDP with a keepalive every 25 seconds. The Azure network security group admits UDP 51820 from `crucibleIpv4/32`. Update that parameter if the home address changes. Leave home router port forwarding untouched.

The VM firewall blocks forwarded Azure metadata requests, non-root host metadata requests and host or cross-network connections to the private bridge. The root deployment service still needs the VM identity. Host root and Docker administrators are trusted on both machines. Do not grant either to app containers.

## Prepare the two hosts

Run host commands as root in trusted administrative terminals. Copy reviewed files with LF endings. Keep shell tracing off. Use the infrastructure deployment outputs for `publicIpAddress` and `developmentVaultName`. Do not send private keys, device sign-in codes or bucket credentials through chat, CI or command arguments.

On Azure, wait for cloud-init and the data disk check. Install the reviewed `scripts/azure/network/` directory at `/opt/fairbooru/scripts/azure/network/` with root ownership. Before the first application deployment, run the following if the VM installer hasn't already done so.

```
cd /opt/fairbooru/scripts/azure/network
chmod 0644 relay.cjs
python3 vm.py install
docker pull node@sha256:a0b9bf06e4e6193cf7a0f58816cc935ff8c2a908f81e6f1a95432d679c54fbfd
```

Keep the VM public key printed by `install`. The command sets up the traffic guard, verifies the isolated Docker network and retains the private key under `/etc/fairbooru/wireguard`. Repeating the command preserves usage and key material.

On Crucible, verify the existing disk 3 share before writing anything. Run the checks together. The existing share must be dedicated to disk 3 with no cache or secondary storage. Stop if any check fails.

```
(
  set -eu
  base=/mnt/disk3/fairbooru
  test "$(findmnt -no FSTYPE --mountpoint /mnt/disk3)" = xfs
  test "$(realpath -e "$base/state/private")" = "$base/state/private"
  test "$(findmnt -no TARGET --target "$base/state/private")" = /mnt/disk3
  test ! -L "$base/bridge"
  test ! -e "$base/bridge"
  for tool in nsenter ip wg flock docker; do command -v "$tool" >/dev/null; done
  mkdir -m 0700 "$base/bridge"
)
```

Transfer `bridge.sh`, `crucible.sh`, `inventory.py` and `relay.cjs` directly into that directory as root. Keep the bridge files, keys, lease and bucket on disk 3. Avoid staging files in appdata, other shares or the flash boot volume. The optional [startup trigger](#automatic-recovery-on-crucible) is the only change to Unraid's existing boot configuration. Docker uses its existing engine image cache for the pinned, public runtime layers. No relay data volume is allocated.

```
cd /mnt/disk3/fairbooru/bridge
chmod 0600 bridge.sh crucible.sh inventory.py
chmod 0644 relay.cjs
docker pull node@sha256:a0b9bf06e4e6193cf7a0f58816cc935ff8c2a908f81e6f1a95432d679c54fbfd
docker pull mcr.microsoft.com/azure-cli@sha256:32a819682322c5479caff119b47bf5d74ee2c745f779220b719046560c37903a
bash crucible.sh keys
```

This prints only the Crucible public key after validating the healthy pinned S3Proxy container, its private network and the disk 3 state mount. Verify both public keys against the originating terminals before pairing.

## Check for existing media

Run this read-only inventory on Crucible. It lists the private development prefix over the store's own Docker network and prints only the total object count. It makes no writes to the bucket.

```
bash /mnt/disk3/fairbooru/bridge/crucible.sh inventory
```

**Require a verified zero count before starting a fresh development database.** A new database can reuse image IDs. Existing keys could then collide with new uploads. If any objects exist or listing fails, leave the old deployment and its data intact. Reconcile the original database and media before proceeding. Do not clear the prefix.

Immediately before first pairing, pause uploads and stop the old development app and worker while leaving S3Proxy running. Repeat the inventory and keep the old writers offline. The initial `connect` also checks the count. Subsequent reconnects preserve the same object store and database. Repeat this gate manually before any future database replacement.

## Copy the development credentials once

Run this in an interactive Crucible terminal. Set `DEVELOPMENT_VAULT` to the exact `developmentVaultName` output. The operator needs secret-write permission and the vault firewall must temporarily allow Crucible's public egress IP via `operatorIpv4` as a single /32. Confirm the selected tenant and subscription during sign-in.

```
cd /mnt/disk3/fairbooru/bridge
bash crucible.sh vault "$DEVELOPMENT_VAULT"
```

The disposable client accepts only names matching the development vault template. It reads the two root-only files via read-only mounts, validates their format and writes `fairbooru-development-crucible-identity` and `fairbooru-development-crucible-credential`. Login state and temporary files live in memory. The command suppresses secret output. The two writes create independent versions. If interrupted, repeat both before deploying. Remove temporary operator network and role grants after setup.

## Connect and verify

On Azure, use the Crucible **public** key.

```
cd /opt/fairbooru/scripts/azure/network
python3 vm.py connect "$CRUCIBLE_PUBLIC_KEY"
```

On Crucible, use the VM's public IP and **public** key.

```
cd /mnt/disk3/fairbooru/bridge
bash crucible.sh connect "$AZURE_IPV4" "$VM_PUBLIC_KEY"
bash crucible.sh check
```

Allow a keepalive interval for the first handshake and retry `check` if necessary. On Azure, run `python3 /opt/fairbooru/scripts/azure/network/vm.py check`. Both checks require the exact peer, allowed /32 and a handshake within three minutes. The VM also issues an anonymous HEAD through both relays. It expects HTTP 401 or 403 from the private bucket within five seconds. The supervisor repeats this check every 15 seconds. A failure sets `/srv/fairbooru/guard/dev-storage-down`, which tells Caddy to pause development until connectivity recovers. This leaves production and manual pause flags unchanged. Running jobs and transfers already in flight can still fail during an outage.

Before cutover, the release must also pass its signed development upload, HEAD, range reads and cleanup. Production runs its own signed check only during authorized activation against the approved R2 bucket. It uses a random one-pixel PNG under `fairbooru-prod/images/storage-probe/`, verifies the upload with HEAD and two conditional range reads, deletes it and confirms absence.

The VM uses `fairbooru-bridge.service` to restore the tunnel. Crucible's supervisor rechecks the mount and healthy store every five seconds. It stops on drift. A stale supervisor lease also ends the relay.

## Automatic recovery on Crucible

Unraid must start the array, Docker and the private S3Proxy store. The host then creates WireGuard and moves it into a new relay namespace. Restarting the relay container alone cannot do this. Keep the relay unprivileged and let the host supervisor recreate it.

After pairing, verify the installed files against the reviewed revision. As root, print the startup block for inspection. This command makes no boot changes.

```
cd -P /mnt/disk3/fairbooru/bridge
trigger=$(bash ./crucible.sh startup) && printf '%s\n' "$trigger"
```

With approval to change Unraid startup, back up the existing [`/boot/config/go`](https://docs.unraid.net/unraid-os/troubleshooting/common-issues/boot-and-startup-failures/) and add exactly one complete block between the printed BEGIN and END markers, including the markers. Preserve the existing commands and place the block before any final exit. Check the resulting shell syntax and compare the installed block to the output. To start it once during the current boot, run `bash -c "$trigger"` in that terminal. Do not run the rest of the boot file again.

The detached process waits outside the array. Every 30 seconds while disconnected it checks the XFS mount, physical directory, owner, enabled marker and hashes of the three executable files. A new supervisor runs the full store checks and takes an exclusive lock before starting a relay. A running supervisor retains its lease. A missing, unhealthy or changed store closes the bridge until checks pass again. The host verifies both Docker bind mounts against the files in the approved directory before setting up the tunnel. No credential or peer address appears in the boot block.

After a restart allow time for storage health, the next retry and a fresh WireGuard handshake. Verify both ends with `check` and confirm the development login page responds. Without the boot trigger, `bash /mnt/disk3/fairbooru/bridge/crucible.sh resume` starts the supervisor manually once the store is healthy. If any pinned file changes, review the new files and replace the marked block with freshly generated output. The old trigger will reject the new hashes.

For a deliberate disconnect, run `bash /mnt/disk3/fairbooru/bridge/crucible.sh stop` and `systemctl disable --now fairbooru-bridge.service` on the VM. This removes the enabled marker on disk 3. Subsequent restarts leave the bridge off until the operator repeats `connect`. To remove automatic recovery permanently, also remove the marked block from the boot configuration. Preserve the bucket, credentials, traffic meter and production settings.

## Traffic guard

`fairbooru-meter.service` counts transmitted bytes on the VM's single default interface across both sites, including encrypted tunnel traffic and background tasks. It checkpoints every five seconds to `/srv/fairbooru/guard/usage.json` and preserves totals across boots. The first sample includes traffic since boot. At a UTC month change, the entire final sampling interval counts toward the new month.

At **40 GiB** the service logs a warning. At **50 GiB** it creates `/srv/fairbooru/guard/maintenance` for Caddy to serve HTTP 503 on both domains and blocks WireGuard replies. It clears that marker at the next UTC month boundary. Separate pause and production activation flags stay intact. Inspect `journalctl -u fairbooru-meter.service -p warning` and the checkpoint for usage. Restore missing or corrupted accounting state from trusted records before restarting the service. Do not delete the guard directory to clear an incident.

This limits application availability. Azure can still bill for ongoing transfers, maintenance responses, control traffic and other resources. Sampling can miss the last few seconds before a crash. Check actual charges and remaining credits in Azure separately.

Run `python3 -B test/deployment/azure-network-test.py` on Linux for offline checks of mount failures, restart recovery, lock contention, intentional stop, membership, traffic limits and firewall generation. A real reboot, pairing, signed media reads, DNS cutover and billing require separate verification.
