#!/usr/bin/env python3
"""Validate both Unraid Compose environments with synthetic configuration."""

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
COMPOSE_FILE = ROOT / "docker" / "unraid" / "compose.yml"
SECRET_MARKERS = {
    "SECRET_KEY_BASE": "synthetic-phoenix-secret",
    "DATABASE_URL": "ecto://dev_user:synthetic$#db-password@postgres/fairbooru",
    "ANONYMOUS_NAME_SALT": "synthetic-anon-salt",
    "PASSWORD_PEPPER": "synthetic-password-pepper",
    "OTP_SECRET_KEY": "synthetic-otp-secret",
    "SMTP_USERNAME": "synthetic-smtp-user",
    "SMTP_PASSWORD": "synthetic-smtp-password",
    "AWS_ACCESS_KEY_ID": "synthetic-write-key-id",
    "AWS_SECRET_ACCESS_KEY": "synthetic-write-key",
}


def write_env(path: Path, values: dict[str, str]) -> None:
    path.write_text(
        "".join(f"{key}={value}\n" for key, value in values.items()),
        encoding="utf-8",
        newline="\n",
    )


def validate_target(temp: Path, target: str, domain: str, subnet: str, web_ip: str) -> dict:
    project = f"fairbooru-{target}"
    web_port = "8091" if target == "dev" else "8092"
    config_dir = temp / project
    config_dir.mkdir()
    write_env(
        config_dir / ".env",
        {
            "APP_ORIGIN": f"https://{domain}",
            "FAIRBOORU_BASE_PATH": "",
            "PGUSER": f"{target}_user",
            "PGDATABASE": f"{project.replace('-', '_')}",
            "SITE_DOMAINS": domain,
            "CDN_HOST": domain,
            "MAILER_ADDRESS": "noreply@example.test",
            "SMTP_RELAY": "smtp.example.test",
            "SMTP_PORT": "587",
            "GOOGLE_WORKSPACE_CLIENT_ID": f"client-{target}",
            "GOOGLE_WORKSPACE_REDIRECT_URI": f"https://{domain}/auth/google/callback",
            "GOOGLE_WORKSPACE_HOSTED_DOMAINS": "example.test",
            "S3_REGION": "auto",
            "S3_SCHEME": "https",
            "S3_HOST": "0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com",
            "S3_PORT": "443",
            "S3_BUCKET": "shared-private-bucket",
            "FAIRBOORU_PROJECT_NAME": project,
            "FAIRBOORU_PRIVATE_SUBNET": subnet,
            "FAIRBOORU_WEB_IP": web_ip,
            "FAIRBOORU_WEB_BIND_IP": "172.17.0.1",
            "FAIRBOORU_WEB_PORT": web_port,
            "FAIRBOORU_CADDY_TRUSTED_IP": "172.29.0.2",
            "FAIRBOORU_CADDY_REACHABILITY_CONFIRMED": "true",
            "OPENSEARCH_JAVA_OPTS": "-Xms1g -Xmx1g",
        },
    )
    write_env(config_dir / ".secrets.env", SECRET_MARKERS)
    write_env(
        config_dir / ".google-workspace.secrets.env",
        {"GOOGLE_WORKSPACE_CLIENT_SECRET": "synthetic-shared-google-oauth-secret"},
    )
    write_env(
        config_dir / ".postgres.secrets.env",
        {"POSTGRES_PASSWORD": "synthetic-postgres-only-secret"},
    )
    write_env(
        config_dir / ".web.secrets.env",
        {
            "AWS_ACCESS_KEY_ID": "synthetic-read-only-key-id",
            "AWS_SECRET_ACCESS_KEY": "synthetic-read-only-key",
        },
    )
    release = config_dir / "release.env"
    write_env(
        release,
        {
            "FAIRBOORU_APP_IMAGE": "ghcr.io/snowpity/fairbooru-app@sha256:" + "a" * 64,
            "FAIRBOORU_WEB_IMAGE": "ghcr.io/snowpity/fairbooru-web@sha256:" + "b" * 64,
            "FAIRBOORU_MEDIAPROC_IMAGE": "ghcr.io/snowpity/fairbooru-mediaproc@sha256:" + "c" * 64,
            "FAIRBOORU_RELEASE_REVISION": "1" * 40,
            "FAIRBOORU_BASE_PATH": "",
            "FAIRBOORU_OBJECT_PREFIX": project,
        },
    )

    command = [
        "docker",
        "compose",
        "--project-name",
        project,
        "--project-directory",
        str(config_dir),
        "--env-file",
        str(config_dir / ".env"),
        "--env-file",
        str(release),
        "--file",
        str(COMPOSE_FILE),
        "config",
        "--format",
        "json",
    ]
    env = os.environ.copy()
    env.pop("FAIRBOORU_OBJECT_PREFIX", None)
    env.pop("FAIRBOORU_ART_RELEASE", None)
    env["FAIRBOORU_ART_ACCESS"] = "true"
    env["FAIRBOORU_WORKSPACE_RELAY"] = "true"
    result = subprocess.run(command, capture_output=True, text=True, check=False, env=env)
    if result.returncode:
        raise SystemExit(f"docker compose config failed for {target}: {result.stderr}")

    model = json.loads(result.stdout)
    services = model["services"]
    expected = {"postgres", "opensearch", "valkey", "mediaproc", "app", "worker", "web"}
    assert set(services) == expected

    app = services["app"]["environment"]
    worker = services["worker"]["environment"]
    postgres = services["postgres"]["environment"]
    web = services["web"]["environment"]
    assert app["APP_ORIGIN"] == f"https://{domain}"
    for service in (app, worker, web):
        assert service["S3_BUCKET"] == "shared-private-bucket"
        assert service["FAIRBOORU_OBJECT_PREFIX"] == project
    for service in (app, worker):
        assert service["IMAGE_FILE_ROOT"] == "images"
        assert service["AVATAR_URL_ROOT"] == "/avatars"
        assert service["FAIRBOORU_LOCAL_STORAGE"] == "false"
        assert service["FAIRBOORU_ART_ACCESS"] == "false"
        assert service["FAIRBOORU_WORKSPACE_RELAY"] == "false"
    assert "storage" not in model["networks"]

    if target == "dev":
        overlay = COMPOSE_FILE.with_name("development-storage.yml")
        disk_command = command[:-3] + ["--file", str(overlay)] + command[-3:]
        disk = json.loads(subprocess.run(
            disk_command, capture_output=True, text=True, check=True, env=env
        ).stdout)
        assert disk["networks"]["storage"]["external"] is True
        assert disk["networks"]["storage"]["name"] == "fairbooru-storage_default"
        for name in expected - {"app", "worker"}:
            assert disk["services"][name] == services[name]
        for name in ("app", "worker"):
            service = disk["services"][name]
            assert set(service["networks"]) == {"fairbooru", "storage"}
            assert service["environment"]["FAIRBOORU_LOCAL_STORAGE"] == "true"
            assert service["environment"]["FAIRBOORU_ART_ACCESS"] == "false"
            assert service["environment"]["FAIRBOORU_WORKSPACE_RELAY"] == "false"
            assert service["environment"]["S3_BUCKET"] == "fairbooru"
            assert service["environment"]["S3_HOST"] == "store"
            assert service["environment"]["S3_PORT"] == "8080"
            assert service["environment"]["AWS_SECRET_ACCESS_KEY"] == "disabled"
            assert service["environment"]["FAIRBOORU_OBJECT_PREFIX"] == "fairbooru-dev"
            assert not service.get("ports")
            mount, = service["volumes"]
            assert mount["source"] == "/mnt/disk3/fairbooru/state/private/phoenix"
            assert mount["target"] == "/run/fairbooru-storage"
            assert mount["read_only"] and not mount.get("bind", {}).get("create_host_path")
        art_env = {
            **env,
            "FAIRBOORU_ART_RELEASE": "true",
            "SMTP_RELAY": "smtp-relay.gmail.com",
            "SMTP_PORT": "587",
            "MAILER_ADDRESS": "fairbooru@snowpity.org",
        }
        write_env(config_dir / ".secrets.env", {
            **{key: value for key, value in SECRET_MARKERS.items() if not key.startswith("SMTP_")},
            "FAIRBOORU_JANNY_TOKEN": "synthetic-janny",
        })
        art = json.loads(subprocess.run(
            disk_command, capture_output=True, text=True, check=True, env=art_env
        ).stdout)
        for name in ("app", "worker"):
            values = art["services"][name]["environment"]
            assert values["FAIRBOORU_ART_ACCESS"] == values["FAIRBOORU_WORKSPACE_RELAY"] == "true"
            assert values["FAIRBOORU_JANNY_TOKEN"] == "synthetic-janny"
            assert values["SMTP_RELAY"] == "smtp-relay.gmail.com" and values["SMTP_PORT"] == "587"
            assert "SMTP_USERNAME" not in values and "SMTP_PASSWORD" not in values
        for name in expected - {"app", "worker"}:
            assert art["services"][name] == disk["services"][name]
    # A missing prefix must break Compose before any container starts.
    release.write_text(
        release.read_text(encoding="utf-8").replace(f"FAIRBOORU_OBJECT_PREFIX={project}\n", ""),
        encoding="utf-8",
    )
    missing = subprocess.run(command, capture_output=True, text=True, check=False, env=env)
    assert missing.returncode and "FAIRBOORU_OBJECT_PREFIX" in missing.stderr
    assert app["FAIRBOORU_BASE_PATH"] == ""
    assert app["DATABASE_URL"] == SECRET_MARKERS["DATABASE_URL"].replace("$", "$$")
    assert worker["SECRET_KEY_BASE"] == SECRET_MARKERS["SECRET_KEY_BASE"]
    assert app["GOOGLE_WORKSPACE_CLIENT_SECRET"] == "synthetic-shared-google-oauth-secret"
    assert worker["GOOGLE_WORKSPACE_CLIENT_SECRET"] == "synthetic-shared-google-oauth-secret"
    assert postgres["POSTGRES_PASSWORD"] == "synthetic-postgres-only-secret"
    assert "PGPASSWORD" not in app and "PGPASSWORD" not in worker
    assert services["opensearch"]["environment"]["DISABLE_INSTALL_DEMO_CONFIG"] == "true"
    assert services["opensearch"]["environment"]["DISABLE_SECURITY_PLUGIN"] == "true"
    assert "SECRET_KEY_BASE" not in postgres
    assert "DATABASE_URL" not in postgres
    assert web["AWS_ACCESS_KEY_ID"] == "synthetic-read-only-key-id"
    assert web["AWS_SECRET_ACCESS_KEY"] == "synthetic-read-only-key"
    assert "SECRET_KEY_BASE" not in web
    assert "DATABASE_URL" not in web
    assert "SMTP_PASSWORD" not in web
    assert "GOOGLE_WORKSPACE_CLIENT_SECRET" not in web

    web_ports = services["web"]["ports"]
    assert len(web_ports) == 1
    assert web_ports[0]["published"] == web_port
    assert web_ports[0]["target"] == 80
    assert web_ports[0]["host_ip"] == "172.17.0.1"
    for service in expected - {"web"}:
        assert not services[service].get("ports")
    assert services["web"]["networks"]["fairbooru"]["ipv4_address"] == web_ip
    assert set(services["web"]["networks"]) == {"fairbooru"}
    assert set(model["networks"]) == {"fairbooru"}
    assert "volumes" not in model

    expected_data_mounts = {
        "postgres": ("/var/lib/postgresql", config_dir / "data" / "postgres"),
        "opensearch": ("/usr/share/opensearch/data", config_dir / "data" / "opensearch"),
        "valkey": ("/data", config_dir / "data" / "valkey"),
    }
    for service, (target_path, host_path) in expected_data_mounts.items():
        mounts = services[service]["volumes"]
        assert len(mounts) == 1
        assert mounts[0]["type"] == "bind"
        assert Path(mounts[0]["source"]).resolve() == host_path.resolve()
        assert mounts[0]["target"] == target_path
        assert str(host_path.resolve()).startswith(str(config_dir.resolve()))

    return model


def main() -> None:
    dockerignore = set((ROOT / ".dockerignore").read_text(encoding="utf-8").splitlines())
    gitignore = set((ROOT / ".gitignore").read_text(encoding="utf-8").splitlines())
    for pattern in ("**/.env", "**/.env.*", "**/*.secrets.env"):
        assert pattern in dockerignore
        assert pattern in gitignore

    temp = Path(tempfile.mkdtemp(prefix="fairbooru-unraid-compose-test-"))
    try:
        dev = validate_target(temp, "dev", "dev.fairbooru.org", "172.29.246.0/24", "172.29.246.2")
        prod = validate_target(temp, "prod", "fairbooru.org", "172.29.247.0/24", "172.29.247.2")
        for data_name in ("postgres", "opensearch", "valkey"):
            dev_path = Path(dev["services"][data_name]["volumes"][0]["source"])
            prod_path = Path(prod["services"][data_name]["volumes"][0]["source"])
            assert dev_path != prod_path
            assert dev_path.parts[-3:] == ("fairbooru-dev", "data", data_name)
            assert prod_path.parts[-3:] == ("fairbooru-prod", "data", data_name)
        assert dev["networks"]["fairbooru"]["ipam"]["config"][0]["subnet"] != \
            prod["networks"]["fairbooru"]["ipam"]["config"][0]["subnet"]
        dev_port = dev["services"]["web"]["ports"][0]["published"]
        prod_port = prod["services"]["web"]["ports"][0]["published"]
        assert {dev_port, prod_port} == {"8091", "8092"}
        caddy = (COMPOSE_FILE.parent / "Caddyfile").read_text(encoding="utf-8")
        assert "rewrite {args[0]} /{$FAIRBOORU_OBJECT_PREFIX}{args[1]}" in caddy
        assert {line.strip() for line in caddy.splitlines() if "import s3path" in line} == {
            f"import s3path @{root} /{root}/{{re.{root}.1}}"
            for root in ("avatars", "adverts", "badges", "tags")
        }
        print("Unraid Compose isolation and synthetic secret-scope checks passed.")
    finally:
        shutil.rmtree(temp)


if __name__ == "__main__":
    main()
