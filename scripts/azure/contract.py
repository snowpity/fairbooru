"""Inputs shared by the publisher, the operator and the fixed host service."""

import hashlib
import re
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[2]
STACK = ROOT / "docker/azure"
TARGETS = {"dev": "development", "prod": "production"}
SERVICES = ("app", "web", "mediaproc")
GOOGLE = "fairbooru-google-workspace-client-secret"
APP = {
    "SECRET_KEY_BASE": "secret-key-base",
    "DATABASE_URL": "database-url",
    "ANONYMOUS_NAME_SALT": "anonymous-name-salt",
    "PASSWORD_PEPPER": "password-pepper",
    "OTP_SECRET_KEY": "otp-secret-key",
    "FAIRBOORU_JANNY_TOKEN": "janny-token",
}
S3 = {"AWS_ACCESS_KEY_ID": "s3-access-key-id", "AWS_SECRET_ACCESS_KEY": "s3-secret-access-key"}
HEX = r"[0-9a-f]{64}"
RUN = r"[1-9][0-9]{0,18}-[1-9][0-9]{0,4}"
PLACEHOLDERS = {"disabled", "placeholder", "replace-me", "pending", "__fairbooru_fill_me__"}


def require(ok, message="Invalid deployment input"):
    if not ok:
        raise ValueError(message)


def checksum(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def validate(request, target):
    require(type(request) is dict and target in TARGETS)
    extra = "images" if target == "dev" else "promote"
    require(set(request) == {"target", "revision", "run", extra})
    require(request["target"] == target and re.fullmatch(RUN, request["run"]))
    require(re.fullmatch("[0-9a-f]{40}", request["revision"]))
    if target == "prod":
        require(re.fullmatch(RUN, request["promote"]))
    else:
        require(set(request["images"]) == set(SERVICES))
        for image in request["images"].values():
            require(set(image) == {"digest", "sha256"})
            require(re.fullmatch("sha256:" + HEX, image["digest"]))
            require(re.fullmatch(HEX, image["sha256"]))
    return request


def order(run):
    return tuple(map(int, run.split("-")))


def parse_env(raw):
    fields = {}
    for line in raw.splitlines():
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        require(sep and key not in fields and re.fullmatch(r"[a-zA-Z0-9_@.:/-]+", value))
        fields[key] = value
    return fields


def template(target):
    require(target in TARGETS)
    return parse_env((STACK / f"{target}.env.example").read_text())


def check_config(target, data):
    fixed = template(target)
    require(data.keys() == fixed.keys())
    for key in ("PGUSER", "PGDATABASE"):
        require(re.fullmatch("[a-z_][a-z0-9_]{0,62}", data[key]))
        fixed[key] = data[key]
    client = data["GOOGLE_WORKSPACE_CLIENT_ID"]
    require(re.fullmatch(r"\d+-[a-z0-9-]+\.apps\.googleusercontent\.com", client))
    fixed["GOOGLE_WORKSPACE_CLIENT_ID"] = client
    if data["FAIRBOORU_ART_ACCESS"] == "true":
        fixed.update(FAIRBOORU_ART_ACCESS="true", FAIRBOORU_WORKSPACE_RELAY="true",
                     SMTP_RELAY="smtp-relay.gmail.com")
    if target == "prod":
        require(re.fullmatch(r"[0-9a-f]{32}\.r2\.cloudflarestorage\.com", data["S3_HOST"]))
        bucket = data["S3_BUCKET"]
        require(bucket != "disabled" and re.fullmatch("[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket))
        fixed.update(S3_HOST=data["S3_HOST"], S3_BUCKET=bucket)
    require(data == fixed, "Configuration conflicts with the selected environment")


def env_text(data):
    for value in data.values():
        require(value and value == value.strip() and not any(ord(c) < 32 for c in value))
    return "".join(f"{key}={value}\n" for key, value in data.items())


def database(url, password):
    parts = urlsplit(url)
    require(parts.scheme in ("ecto", "postgres", "postgresql") and parts.hostname == "postgres")
    require(parts.port in (5432, None) and not parts.fragment and not parts.query)
    require(unquote(parts.password or "") == password and password)
    return dict(PGUSER=unquote(parts.username or ""), PGDATABASE=unquote(parts.path[1:]))


def credentials(target, config, read):
    check_config(target, config)

    def get(suffix):
        value = read(GOOGLE if suffix == GOOGLE else f"fairbooru-{TARGETS[target]}-{suffix}")
        require(value and value.strip().lower() not in PLACEHOLDERS, "Secret is still a placeholder")
        return value

    app = {key: get(suffix) for key, suffix in APP.items()}
    pg = get("postgres-password")
    require(database(app["DATABASE_URL"], pg).items() <= config.items())
    web = dict.fromkeys(S3, "disabled")
    files = {}
    if target == "dev":
        app.update(web)
        for key, length in (("identity", 20), ("credential", 64)):
            value = get("crucible-" + key)
            require(re.fullmatch("[0-9a-f]{%d}" % length, value))
            files["storage/" + key] = value
    else:
        for key, suffix in S3.items():
            app[key] = get(suffix)
            web[key] = get("web-" + suffix)
            require(app[key] != web[key])
    files.update({
        ".secrets.env": env_text(app),
        ".web.secrets.env": env_text(web),
        ".google-workspace.secrets.env": env_text({"GOOGLE_WORKSPACE_CLIENT_SECRET": get(GOOGLE)}),
        ".postgres.secrets.env": env_text({"POSTGRES_PASSWORD": pg}),
    })
    return files, pg
