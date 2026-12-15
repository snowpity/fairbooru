"""Stream one Compose project's PostgreSQL archive through age before writing to disk."""

import argparse
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import uuid4

from cloud import put_blob, settings
from contract import TARGETS, checksum, require


def postgres_container(target):
    result = subprocess.run(
        [
            "docker", "ps", "--quiet", "--no-trunc",
            "--filter", f"label=com.docker.compose.project=fairbooru-{target}",
            "--filter", "label=com.docker.compose.service=postgres",
        ],
        capture_output=True, text=True, check=True, timeout=30,
    )
    container = result.stdout.strip()
    require(re.fullmatch("[0-9a-f]{64}", container), "Expected exactly one running PostgreSQL container")
    return container


def encrypted_dump(container, recipient, path):
    command = [
        "docker", "exec", "--user", "postgres", container, "sh", "-ec",
        'exec pg_dump --format=custom --no-acl --no-password '
        '--username="$POSTGRES_USER" --dbname="$POSTGRES_DB"',
    ]
    # Keep database contents and SQL diagnostics out of local files and the journal.
    with path.open("xb") as archive, subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    ) as dump:
        try:
            subprocess.run(
                ["age", "--encrypt", "--recipient", recipient],
                stdin=dump.stdout, stdout=archive, stderr=subprocess.DEVNULL, check=True, timeout=900,
            )
            # Encryption can succeed on an incomplete stream if the dump failed.
            require(dump.wait(timeout=30) == 0, "PostgreSQL dump failed")
        finally:
            if dump.poll() is None:
                dump.kill()


def backup(target):
    require(target in TARGETS)
    recipient = settings()["backupRecipient"]
    require(re.fullmatch("age1[a-z0-9]{58}", recipient), "Expected a public age recipient")
    subprocess.run(["/usr/local/sbin/fairbooru-check-data"], check=True, timeout=15)
    container = postgres_container(target)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    name = f"postgres/{stamp}-{uuid4().hex}.dump.age"
    with TemporaryDirectory(prefix=".backup-", dir="/srv/fairbooru") as directory:
        archive = Path(directory) / "postgres.dump.age"
        encrypted_dump(container, recipient, archive)
        require(archive.stat().st_size > 0)
        digest = checksum(archive)
        put_blob(f"{target}-backups", name, archive)
    print(f"Backup uploaded {target}-backups/{name} sha256={digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("target", choices=TARGETS)
    args = parser.parse_args()
    try:
        backup(args.target)
    except Exception as error:
        print(f"{args.target} backup failed ({type(error).__name__})", file=sys.stderr)
        sys.exit(1)
