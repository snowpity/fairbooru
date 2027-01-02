"""One-time operator actions from a trusted Linux admin host using az login."""

import argparse
import base64
import gzip
import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

from contract import (APP, GOOGLE, PLACEHOLDERS, ROOT, S3, TARGETS, checksum, check_config, database,
                      env_text, require, template)

GROUP = "fairbooru"
SOURCE = "janny-keys"
# SHA-256 of scripts/azure/host.py from the original Azure installation.
ORIGINAL_HOST = "10ab880b159964c870c9dec9b8218624e0f9c312d6558a7dfdd2fb42df5b93ee"
OPTIONAL = ("smtp-username", "smtp-password", "alt-s3-access-key-id", "alt-s3-secret-access-key",
            "camo-key", "hcaptcha-secret-key", "tumblr-api-key")


def az(*args):
    result = subprocess.run(["az", *args, "--only-show-errors", "--output", "json"],
                            capture_output=True, check=True, timeout=1200)
    return json.loads(result.stdout) if result.stdout.strip() else None


def outputs():
    raw = az("deployment", "group", "show", "-g", GROUP, "-n", GROUP, "--query", "properties.outputs")
    data = {key: value["value"] for key, value in raw.items()}
    require(data["vmName"] == "fairbooru-vm")
    account = data["storageAccountName"]
    require(re.fullmatch("fb[a-z0-9]{13}", account))
    for target, name in TARGETS.items():
        require(data[name + "VaultName"] == f"kv-fb-{target}-{account[2:]}")
    return data


def upload(data, container, name, path, overwrite=False):
    az("storage", "blob", "upload", "--auth-mode", "login", "--account-name",
       data["storageAccountName"], "--container-name", container, "--name", name,
       "--file", str(path), "--overwrite", str(overwrite).lower())


def allowlist(target):
    suffixes = [*APP.values(), "postgres-password", *OPTIONAL]
    if target == "prod":
        suffixes.extend(S3.values())
    return [GOOGLE] + ["fairbooru-" + TARGETS[target] + "-" + key for key in suffixes]


def inventory(vault):
    rows = az("keyvault", "secret", "list", "--vault-name", vault, "--query",
              "[].{name:name,enabled:attributes.enabled,expires:attributes.expires,after:attributes.notBefore}")
    return {row["name"]: row for row in rows}


def value(vault, key):
    return az("keyvault", "secret", "show", "--vault-name", vault, "--name", key, "--query", "value")


def transfer(data, directory):
    names = inventory(SOURCE)
    for target, environment in TARGETS.items():
        vault = data[environment + "VaultName"]
        existing = inventory(vault)
        for key in allowlist(target):
            metadata = names.get(key)
            if not metadata or not metadata["enabled"]:
                print("Absent or disabled", key)
                continue
            original = value(SOURCE, key)
            if not original or original.strip().lower() in PLACEHOLDERS:
                print("Pending setup", key)
                continue
            if key in existing:
                require(existing[key]["enabled"] and value(vault, key) == original,
                        "Different destination value. Review rotation for " + key)
                continue
            temp = directory / "secret"
            try:
                temp.write_bytes(original.encode("utf-8"))
                args = []
                for field, option in [("expires", "--expires"), ("after", "--not-before")]:
                    if metadata.get(field):
                        args.extend([option, metadata[field]])
                az("keyvault", "secret", "set", "--vault-name", vault, "--name", key,
                   "--file", str(temp), "--encoding", "utf-8", "--query", "id", *args)
                require(value(vault, key) == original)
                print("Verified", environment, key)
            finally:
                temp.unlink(missing_ok=True)


def configure(data, directory, client):
    require(re.fullmatch(r"\d+-[a-z0-9-]+\.apps\.googleusercontent\.com", client))
    for target, environment in TARGETS.items():
        config = template(target)
        config["GOOGLE_WORKSPACE_CLIENT_ID"] = client
        vault = data[environment + "VaultName"]
        prefix = "fairbooru-" + environment + "-"
        try:
            config.update(database(value(vault, prefix + "database-url"),
                                   value(vault, prefix + "postgres-password")))
        except (subprocess.CalledProcessError, ValueError):
            if target == "dev":
                raise
            print("Production database settings pending")
        if target == "dev":
            check_config(target, config)
        path = directory / "runtime.env"
        path.write_text(env_text(config))
        upload(data, target + "-config", "versions/" + checksum(path) + ".env", path, True)
        # Initial setup must not overwrite a previously activated configuration.
        live = az("storage", "blob", "exists", "--auth-mode", "login", "--account-name",
                  data["storageAccountName"], "--container-name", target + "-config",
                  "--name", "runtime.env", "--query", "exists")
        if not live:
            upload(data, target + "-config", "runtime.env", path)
        print(environment, "configuration version", checksum(path), "preserved current" if live else "initialized")


def installer(data, recipient, digest):
    require(re.fullmatch("age1[a-z0-9]{58}", recipient))
    public = {k: data[k] for k in ("storageAccountName", "developmentVaultName", "productionVaultName")}
    public["backupRecipient"] = recipient
    # This operator-controlled bootstrap is intentionally separate from release publication.
    return f"""#!/bin/bash
set -eu
test -f /var/lib/fairbooru-bootstrap.complete
/usr/local/sbin/fairbooru-check-data
test ! -e /etc/fairbooru.json
test -z "$(ls -A /opt/fairbooru)"
umask 077
work=$(mktemp -d)
cd "$work"
python3 - <<'PY'
import json, urllib.request, hashlib
from email.utils import formatdate
req = urllib.request.Request('http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fstorage.azure.com%2F', headers={{"Metadata":"true"}})
token = json.load(urllib.request.urlopen(req,timeout=10))['access_token']
req = urllib.request.Request("https://{public['storageAccountName']}.blob.core.windows.net/bootstrap/{digest}.tar",
                             headers={{"Authorization":"Bearer "+token, "x-ms-version":"2023-11-03",
                                      "x-ms-date":formatdate(usegmt=True)}})
archive = urllib.request.urlopen(req,timeout=60).read(8*1024*1024)
if hashlib.sha256(archive).hexdigest() != "{digest}":
    raise ValueError("Bootstrap digest mismatch")
open("bundle.tar","xb").write(archive)
PY
tar --no-same-owner -xpf bundle.tar -C /opt/fairbooru
unlink bundle.tar
cd /
rmdir "$work"
printf '%s\\n' '{json.dumps(public)}' > /etc/fairbooru.json
bash /opt/fairbooru/scripts/azure/install.sh
echo FAIRBOORU_INSTALLED
"""


def install(data, directory, recipient):
    path = directory / "bundle.tar"
    subprocess.run(["git", "archive", "--format=tar", "-o", str(path), "HEAD", "docker/azure",
                    "scripts/azure"], cwd=ROOT, check=True)
    digest = checksum(path)
    script = directory / "install.sh"
    script.write_text(installer(data, recipient, digest))
    upload(data, "bootstrap", digest + ".tar", path, True)
    result = az("vm", "run-command", "invoke", "-g", GROUP, "-n", data["vmName"],
                "--command-id", "RunShellScript", "--scripts", "@" + str(script))
    message = result["value"][0]["message"]
    require("FAIRBOORU_INSTALLED" in message, "Inspect the VM bootstrap and cloud-init status")
    public_key = re.search(r"(?m)^([A-Za-z0-9+/]{43}=)\s*$", message)
    require(public_key, "Read the VM public key with vm.py install")
    print("WireGuard public key", public_key[1])


def promotion_installer(actor, source):
    """One-time upgrade from the original reconciler. Never accept publisher-supplied code."""
    require(re.fullmatch("[1-9][0-9]{0,18}", actor))
    digest = hashlib.sha256(source).hexdigest()
    encoded = base64.b64encode(gzip.compress(source, mtime=0)).decode("ascii")
    return f"""#!/bin/sh
set -eu
umask 077
cd /opt/fairbooru/scripts/azure
exec 9>>/run/fairbooru.lock
flock -n 9
test -f /etc/fairbooru/prod-approved
test ! -e /srv/fairbooru/prod/interrupted
test ! -e /srv/fairbooru/prod/pending.json
test -z "$(find /etc/fairbooru -name 'promote-*' -print -quit)"
policy=/etc/fairbooru/prod-github-actor
if test -e "$policy"; then test "$(cat "$policy")" = "{actor}"; fi
if ! echo '{digest}  host.py' | sha256sum -c --status; then
    echo '{ORIGINAL_HOST}  host.py' | sha256sum -c
    tmp=$(mktemp .host.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    echo '{encoded}' | base64 -d | gzip -d > "$tmp"
    echo "{digest}  $tmp" | sha256sum -c
    python3 -B -c 'import runpy,sys; assert "authorize_promotion" in runpy.run_path(sys.argv[1])' "$tmp"
    test ! -e /etc/fairbooru/host.py.before-github
    cp -p host.py /etc/fairbooru/host.py.before-github
    mv "$tmp" host.py
fi
echo '{actor}' > "$policy.new"
mv "$policy.new" "$policy"
echo FAIRBOORU_GITHUB_PROMOTION_ENABLED
"""


def enable_promotion(data, directory, actor):
    source = subprocess.check_output(["git", "show", "HEAD:scripts/azure/host.py"], cwd=ROOT)
    require(b"def authorize_promotion(" in source)
    script = directory / "promotion.sh"
    script.write_text(promotion_installer(actor, source))
    result = az("vm", "run-command", "invoke", "-g", GROUP, "-n", data["vmName"],
                "--command-id", "RunShellScript", "--scripts", "@" + str(script))
    require("FAIRBOORU_GITHUB_PROMOTION_ENABLED" in result["value"][0]["message"],
            "Check for a busy host, an existing approval or unexpected host version")
    print("GitHub production dispatch enabled for account ID", actor)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--subscription", required=True)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("transfer")
    commands.add_parser("configure").add_argument("--client-id", required=True)
    commands.add_parser("install").add_argument("--backup-recipient", required=True)
    commands.add_parser("enable-promotion").add_argument("--actor-id", required=True)
    args = parser.parse_args()
    os.umask(0o077)
    require(az("account", "show", "--query", "id") == args.subscription)
    require(az("group", "show", "-n", GROUP, "--query", "location") == "eastus")
    deployment = outputs()
    require(subprocess.check_output(["findmnt", "-nro", "FSTYPE", "--target", "/dev/shm"],
                                    text=True).strip() == "tmpfs")
    with tempfile.TemporaryDirectory(dir="/dev/shm") as work:
        directory = Path(work)
        if args.action == "transfer":
            transfer(deployment, directory)
        elif args.action == "configure":
            configure(deployment, directory, args.client_id)
        elif args.action == "enable-promotion":
            enable_promotion(deployment, directory, args.actor_id)
        else:
            install(deployment, directory, args.backup_recipient)
