#!/usr/bin/env python3
"""Root-only reconciler. All commands, paths and services are local policy."""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import cloud
from contract import (ROOT, STACK, SERVICES, TARGETS, checksum, credentials, env_text,
                      order, parse_env, require, validate)

SCRIPTS = ROOT / "scripts/azure"
DATA = Path("/srv/fairbooru")
GUARD = DATA / "guard"
POLICY = Path("/etc/fairbooru")
RUN = Path("/run/fairbooru")
STATEFUL = {"postgres": "/var/lib/postgresql", "opensearch": "/usr/share/opensearch/data",
            "valkey": "/data"}
APPLICATION = ("app", "worker", "mediaproc", "web")


def command(*args, extra=None, timeout=600):
    # Neither Docker nor application error output belongs in the journal or status container.
    env = {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
           "HOME": "/root", **(extra or {})}
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, env=env, timeout=timeout).stdout.strip()


def write(path, contents):
    tmp = path.with_name(path.name + ".new")
    tmp.write_text(contents)
    tmp.replace(path)


def record(path):
    return json.loads(path.read_bytes()) if path.is_file() else None


def image_tag(target, service, item):
    return f"fairbooru-{target}-{service}:sha256-" + item["sha256"]


def check_images(target, release):
    for service, image in release["images"].items():
        tag = image_tag(target, service, image)
        actual = command("docker", "image", "inspect", "--format", "{{.Id}}", tag)
        require(actual == release["ids"][service])


def github(path):
    # Public repository. Never forward Azure credentials or follow redirects.
    url = "https://api.github.com/repos/snowpity/fairbooru/" + path
    with cloud.CLIENT.open(url, timeout=15) as response:
        return json.load(response)


def authorize_promotion(request):
    operator = POLICY / "prod-github-actor"
    if not operator.exists():
        # Hosts opt in once, independently of routine image releases.
        require((POLICY / ("promote-" + request["promote"])).is_file())
        return

    actor = operator.read_text().strip()
    require(re.fullmatch("[1-9][0-9]{0,18}", actor))
    run_id, attempt = order(request["run"])
    require(attempt == 1, "Start a new production dispatch instead of rerunning a job")
    path = f"actions/runs/{run_id}"
    run = github(path)
    require(run["id"] == run_id and run["run_attempt"] == attempt)
    require(run["repository"]["id"] == run["head_repository"]["id"] == 1488588876)
    require(run["path"] == ".github/workflows/deploy.yml" and run["event"] == "workflow_dispatch")
    require(run["actor"]["id"] == run["triggering_actor"]["id"] == int(actor))
    require(run["head_branch"] == "master" and run["head_sha"] == request["revision"])
    require(run["status"] == "in_progress")
    jobs = github(path + f"/attempts/{attempt}/jobs")["jobs"]
    name = f"Promote development {request['promote']} to production"
    require(any(job["name"] == name and job["status"] == "in_progress" for job in jobs))
    require(github("git/ref/heads/master")["object"]["sha"] == request["revision"])


def promotion(request):
    active = record(DATA / "dev/active.json")
    authorize_promotion(request)
    require(active and active["request"]["run"] == request["promote"])
    require(active["request"]["revision"] == request["revision"])
    require(not (DATA / "dev/interrupted").exists())
    check_images("dev", active)
    health("dev", active)
    return active


def import_images(request):
    target = request["target"]
    source = promotion(request) if target == "prod" else None
    images = source["images"] if source else request["images"]
    ids = {}
    for name, image in images.items():
        tag = image_tag(target, name, image)
        if source:
            command("docker", "tag", source["ids"][name], tag)
        else:
            require(shutil.disk_usage(DATA).free > 12 * 1024**3)
            with tempfile.TemporaryDirectory(dir=DATA) as work:
                archive = Path(work) / "image.tar"
                cloud.download("dev-releases", f"releases/{request['run']}/{name}.tar", archive)
                require(checksum(archive) == image["sha256"])
                command("skopeo", "copy", "oci-archive:" + str(archive), "docker-daemon:" + tag)
        inspect = command("docker", "image", "inspect", "--format",
                          '{{.Id}} {{index .Config.Labels "org.opencontainers.image.revision"}} {{.Architecture}}',
                          tag)
        digest, revision, arch = inspect.split()
        require(re.fullmatch("sha256:[0-9a-f]{64}", digest))
        require(revision == request["revision"] and arch == "amd64")
        if source:
            require(digest == source["ids"][name])
        ids[name] = digest
    return {"request": request, "images": images, "ids": ids}


def prune(target):
    saved = [record(DATA / target / name) for name in ("active.json", "previous.json")]
    for service in SERVICES:
        repo = f"fairbooru-{target}-{service}"
        protected = {image_tag(target, service, r["images"][service]) for r in saved if r}
        tags = command("docker", "image", "ls", "--format", "{{.Repository}}:{{.Tag}}", repo)
        for tag in tags.splitlines():
            if tag not in protected and re.fullmatch(repo + ":sha256-[0-9a-f]{64}", tag):
                command("docker", "image", "rm", tag)


def compose(target, *args, extra=None):
    directory = DATA / target
    files = ["-f", STACK / "compose.yml"]
    if target == "dev":
        files.extend(["-f", STACK / "development-storage.yml"])
    return command("docker", "compose", "--project-name", "fairbooru-" + target,
                   "--project-directory", directory, "--env-file", directory / ".env",
                   "--env-file", directory / "release.env", *files, *args, extra=extra)


def render(target, release):
    directory = DATA / target
    config = release["config"]
    files, pg = credentials(target, config, lambda key: cloud.secret(target, key))
    if target == "prod":
        # No shared development service credential may open the production integration.
        require(cloud.secret("dev", "fairbooru-development-janny-token") !=
                cloud.secret("prod", "fairbooru-production-janny-token"))
    private = RUN / target
    private.mkdir(parents=True, exist_ok=True)
    for name, value in files.items():
        path = private / name
        if name.startswith("storage/"):
            path.parent.mkdir(exist_ok=True)
            path.parent.chmod(0o711)
            write(path, value)
            os.chown(path, 1000, 1000)
            path.chmod(0o400)
        else:
            write(path, value)
            link = directory / name
            if not link.is_symlink():
                link.symlink_to(path)
            require(link.readlink() == path)
    values = {f"FAIRBOORU_{key.upper()}_IMAGE": image_tag(target, key, image)
              for key, image in release["images"].items()}
    values.update(FAIRBOORU_RELEASE_REVISION=release["request"]["revision"],
                  FAIRBOORU_OBJECT_PREFIX="fairbooru-" + target)
    write(directory / ".env", env_text(config))
    write(directory / "release.env", env_text(values) + "FAIRBOORU_BASE_PATH=\n")
    compose(target, "config", "--quiet")
    return pg


def health(target, release):
    running = compose(target, "ps", "--status", "running", "--services").splitlines()
    require(set(running) == set(STATEFUL) | set(APPLICATION))
    for service in APPLICATION:
        cid = compose(target, "ps", "-q", service)
        info = command("docker", "inspect", "--format", "{{.Image}} {{.State.Health.Status}}", cid)
        require(info == release["ids"]["app" if service == "worker" else service] + " healthy")
    url = "http://127.0.0.1:" + release["config"]["FAIRBOORU_WEB_PORT"]
    html = command("curl", "-fsS", "--max-time", "10", url + "/sessions/new")
    for asset in (r"/css/application(?:-[a-f0-9]+)?\.css", r"/js/archive(?:-[a-f0-9]+)?\.js"):
        match = re.search('"(' + asset + r'(?:\?vsn=d)?)"', html)
        require(match)
        command("curl", "-fsS", "--max-time", "10", "-o", "/dev/null", url + match[1])


def start_data(target):
    for service, mount in STATEFUL.items():
        path = DATA / target / "data" / service
        path.mkdir(parents=True, exist_ok=True)
        require(not path.is_symlink())
        compose(target, "run", "--rm", "-T", "--no-deps", "--user", "0:0", "--entrypoint",
                "/bin/sh", service, "-c", f'chown "$(id -u {service}):$(id -g {service})" {mount}')
    compose(target, "up", "-d", "--no-recreate", "--wait", "--wait-timeout", "300", *STATEFUL)


def preflight(target, config):
    def probe(code):
        compose(target, "run", "--rm", "--no-deps", "-T", "app", "philomena", "eval", code)

    if target == "dev":
        command("python3", SCRIPTS / "network/vm.py", "check")
        probe("Philomena.Release.verify_development_storage()")
    else:
        probe("Philomena.Release.verify_production_storage()")
    probe("Philomena.Archive.Janny.verify!()")
    if config["FAIRBOORU_WORKSPACE_RELAY"] == "true":
        probe("Philomena.Mailer.WorkspaceRelay.verify!()")


def docker_invocation():
    invocation = command("systemctl", "show", "--property=InvocationID", "--value", "docker.service")
    require(re.fullmatch("[a-f0-9]{32}", invocation))
    return invocation


def start(target, release):
    invocation = docker_invocation()
    compose(target, "up", "-d", "--no-deps", "--force-recreate", "--wait",
            "--wait-timeout", "270", *APPLICATION)
    health(target, release)
    write(RUN / target / "booted", invocation)


def backup(target):
    print(command("python3", SCRIPTS / "backup.py", target, timeout=1900), flush=True)


def deploy(target, request, previous):
    directory = DATA / target
    print(target, "validating images and settings", flush=True)
    config = parse_env(cloud.read_blob(target + "-config", "runtime.env"))
    if previous:
        require(all(config[k] == previous["config"][k] for k in ("PGUSER", "PGDATABASE")))
    release = import_images(request)
    release["config"] = config
    password = render(target, release)
    print(target, "checking dependencies", flush=True)
    preflight(target, config)
    start_data(target)

    def setup(*args):
        initialized = "true" if previous else "false"
        compose(target, "run", "--rm", "--no-deps", "-T", "-e", "PGHOST=postgres",
                "-e", "PGPASSWORD", "-e", "FAIRBOORU_REQUIRE_INITIALIZED=" + initialized,
                "app", "/usr/local/bin/setup-production",
                *args, extra={"PGPASSWORD": password})

    setup("--preflight")
    require(approved(target) and not (GUARD / "maintenance").exists())
    print(target, "saving restore point and applying release", flush=True)
    interrupted = directory / "interrupted"
    write(interrupted, request["run"])
    try:
        if previous:
            compose(target, "stop", *APPLICATION)
            backup(target)
            write(directory / "previous.json", json.dumps(previous))
    except Exception:
        # The schema has not yet changed. Recover the prior service in place.
        render(target, previous)
        start(target, previous)
        interrupted.unlink()
        raise
    try:
        setup()
        start(target, release)
        require(approved(target))
        write(directory / "active.json", json.dumps(release))
        interrupted.unlink()
    except Exception:
        # Never run an older release against a possibly changed schema.
        compose(target, "stop", *APPLICATION)
        raise


def approved(target):
    return (POLICY / (target + "-approved")).is_file() and not (POLICY / (target + "-hold")).exists()


def sync(target):
    directory = DATA / target
    directory.mkdir(exist_ok=True)
    pending = directory / "pending.json"
    if pending.exists():
        report(target, pending)
    require(not (directory / "interrupted").exists(), "Operator recovery required")
    previous = record(directory / "active.json")
    booted = RUN / target / "booted"
    if previous and (not booted.exists() or booted.read_text() != docker_invocation()):
        print(target, "recovering current release after host or Docker restart", flush=True)
        check_images(target, previous)
        render(target, previous)
        preflight(target, previous["config"])
        start_data(target)
        start(target, previous)
    # A timer resuming after maintenance must never deploy a long-expired request.
    raw = cloud.read_blob(target + "-releases", "desired.json", optional=True, max_age=900)
    if not raw:
        return
    request = validate(json.loads(raw), target)
    last = directory / "last"
    if last.is_file() and order(request["run"]) <= order(last.read_text()):
        return
    write(last, request["run"])
    healthy = False
    try:
        prune(target)
        deploy(target, request, previous)
        healthy = True
    finally:
        write(pending, json.dumps({"release": request, "healthy": healthy}))
        report(target, pending)
        prune(target)


def report(target, pending):
    data = record(pending)
    cloud.put_blob(target + "-status", data["release"]["run"] + ".json", pending)
    pending.unlink()


def main(action):
    require(action in ("sync", "backup") and os.geteuid() == 0 and DATA.is_mount())
    os.umask(0o077)
    command("/usr/local/sbin/fairbooru-check-data")
    errors = []
    for target in ("prod", "dev"):
        try:
            if action == "backup":
                if (DATA / target / "active.json").exists():
                    backup(target)
            elif approved(target) and not (GUARD / "maintenance").exists():
                command("systemctl", "is-active", "--quiet", "fairbooru-meter")
                sync(target)
        except Exception as exc:
            print(target, action, "failed", type(exc).__name__, flush=True)
            errors.append(target)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
