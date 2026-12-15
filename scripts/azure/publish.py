"""Publish data only. This process has no Key Vault or VM permissions."""

import json
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

from contract import SERVICES, TARGETS, checksum, require, validate


def az_blob(action, account, container, name, path, *options):
    subprocess.run(["az", "storage", "blob", action, "--account-name", account,
                    "--container-name", container, "--name", name, "--file", str(path),
                    "--auth-mode", "login", "--only-show-errors", "-o", "none", *options],
                   check=True, timeout=600, stderr=subprocess.PIPE if action == "download" else None)


def publish(directory):
    env = os.environ
    target = next(t for t, name in TARGETS.items() if name == env["TARGET"])
    account = env["ACCOUNT"]
    require(re.fullmatch("[a-z0-9]{3,24}", account))
    run = env["GITHUB_RUN_ID"] + "-" + env["GITHUB_RUN_ATTEMPT"]
    request = {"revision": env["REVISION"], "run": run, "target": target}
    if target == "dev":
        request["images"] = {
            name: {"digest": env[name.upper() + "_DIGEST"], "sha256": "0" * 64}
            for name in SERVICES
        }
    else:
        request["promote"] = env["DEVELOPMENT_RUN"]
    validate(request, target)

    for name, image in request.get("images", {}).items():
        path = directory / (name + ".tar")
        source = f"docker://ghcr.io/snowpity/fairbooru-{name}@" + image["digest"]
        subprocess.run(["skopeo", "--override-arch", "amd64", "--override-os", "linux",
                        "copy", "--authfile", str(Path(env.get("DOCKER_CONFIG", Path.home() / ".docker")) / "config.json"),
                        source, f"oci-archive:{path}"], check=True, timeout=450)
        image["sha256"] = checksum(path)
        az_blob("upload", account, "dev-releases", f"releases/{run}/{name}.tar", path)
        path.unlink()

    # Reject obsolete or rolled-back builds, including old workflow reruns.
    head = subprocess.check_output(["gh", "api", "repos/snowpity/fairbooru/commits/master",
                                    "--jq", ".sha"], text=True, timeout=30).strip()
    require(head == request["revision"], "Master advanced, run the latest release")
    manifest = directory / "desired.json"
    manifest.write_text(json.dumps(request))
    az_blob("upload", account, target + "-releases", "desired.json", manifest, "--overwrite")
    print(f"Waiting for host confirmation of {target} release {run}", flush=True)
    status = directory / "status.json"
    for _ in range(45):
        time.sleep(25)
        try:
            az_blob("download", account, target + "-status", run + ".json", status, "--overwrite")
        except subprocess.CalledProcessError:
            continue
        result = json.loads(status.read_bytes())
        require(result == {"release": request, "healthy": True},
                "Release rejected or failed. Check the host journal before retrying.")
        with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
            summary.write(f"Verified {TARGETS[target]} release `{run}` at `{head}`.\n")
        return
    raise TimeoutError("Deployment unconfirmed. Inspect host state before retrying.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        publish(Path(work))
