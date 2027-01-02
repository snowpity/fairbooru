"""Offline deployment boundary and failure-path tests. No account or Docker required."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/azure"))

import cloud
import contract as c
import host
import provision
import publish


def request(target="dev"):
    data = {"revision": "c" * 40, "run": "123-1", "target": target}
    if target == "dev":
        data["images"] = {service: {"digest": "sha256:" + "a" * 64, "sha256": "b" * 64}
                          for service in c.SERVICES}
    else:
        data["promote"] = "122-1"
    return data


def config(target="dev"):
    values = c.template(target)
    values["GOOGLE_WORKSPACE_CLIENT_ID"] = "123-client.apps.googleusercontent.com"
    if target == "prod":
        values.update(S3_HOST="b" * 32 + ".r2.cloudflarestorage.com", S3_BUCKET="org-art")
    return values


def secret(name):
    if name.endswith("database-url"):
        return "postgres://philomena:x%40foo@postgres:5432/philomena"
    if name.endswith("postgres-password"):
        return "x@foo"
    if name.endswith("crucible-identity"):
        return "b" * 20
    if name.endswith("crucible-credential"):
        return "c" * 64
    return name


class Boundary(unittest.TestCase):
    @unittest.skipUnless(os.name == "posix", "uses the release shell")
    def test_database_preflight_requires_a_real_query(self):
        script = """
        pg_isready() { return 0; }
        wget() { return 0; }
        psql() { if [ "$REPLY" = fail ]; then return 2; fi; echo "$REPLY"; }
        set -- --preflight
        . docker/production/setup-production
        """
        for result, existing, ok in (("fail", "false", False), ("", "false", False),
                                     ("f", "true", False), ("f", "false", True), ("t", "true", True)):
            with self.subTest(result=result, existing=existing):
                run = subprocess.run(["sh", "-ec", script], cwd=ROOT, capture_output=True,
                                     env=dict(os.environ, REPLY=result, FAIRBOORU_REQUIRE_INITIALIZED=existing))
                self.assertEqual(run.returncode == 0, ok, run.stderr)

    def test_workflow_only_accepts_verified_master(self):
        workflow = (ROOT / ".github/workflows/deploy.yml").read_text()
        for guard in ("github.ref == 'refs/heads/master'", "vars.FAIRBOORU_AZURE_READY == 'true'",
                      "github.event.workflow_run.event == 'push'", "github.event.workflow_run.head_repository",
                      "head_sha=$REVISION", "FAIRBOORU_PRODUCTION_ENABLED", "actions/workflows/ci.yml",
                      "environment: " + "$" + "{{ needs.validate.outputs.target }}", "DEVELOPMENT_RUN"):
            self.assertIn(guard, workflow)
        self.assertEqual(workflow.count("id-token: write"), 1)
        self.assertNotIn("id-token: write", workflow.partition("  release:\n")[0])
        for forbidden in ("self-hosted", "az vm", "az keyvault", "AZURE_CLIENT_SECRET", "scripts/unraid"):
            self.assertNotIn(forbidden, workflow)
        release = workflow.partition("  release:\n")[2]
        self.assertIn("github.event_name == 'workflow_dispatch'", release)
        self.assertIn("github.run_attempt == '1'", release)
        self.assertIn("format('Promote development {0} to production', needs.validate.outputs.development_run)", release)
        self.assertIn("DEVELOPMENT_RUN: ${{ needs.validate.outputs.development_run }}", release)

    @unittest.skipUnless(os.name == "posix", "uses the workflow shell")
    def test_dispatch_selects_successful_development_job_for_current_build(self):
        workflow = (ROOT / ".github/workflows/deploy.yml").read_text()
        check = textwrap.dedent(workflow.split("run: |\n", 1)[1].split("\n  build-and-publish:", 1)[0])
        shell = """
        gh() {
          case "$2" in
            */commits/master) echo "$HEAD_SHA" ;;
            */workflows/ci.yml/runs*head_sha="$REVISION") echo "$CI_RESULT" ;;
            */workflows/deploy.yml/runs*"head_sha=$REVISION&status=success"*) echo "$RUNS" ;;
            */runs/124/attempts/1/jobs) echo false ;;
            */runs/123/attempts/2/jobs) echo true ;;
            *) return 1 ;;
          esac
        }
        """
        sha = "c" * 40
        env = dict(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_RUN_ATTEMPT="1", TARGET="production",
                   GITHUB_REPOSITORY="test/archive", REVISION=sha, HEAD_SHA=sha, CI_RESULT="success",
                   DEVELOPMENT_RUN="", RUNS="124-1 123-2", GITHUB_OUTPUT="/dev/stdout")
        cases = [
            ({}, "development_run=123-2"),
            (dict(DEVELOPMENT_RUN="120-1", RUNS=""), "development_run=120-1"),
            (dict(TARGET="development", GITHUB_EVENT_NAME="workflow_run", RUNS=""), "target=development"),
            (dict(GITHUB_EVENT_NAME="workflow_run"), None),
            (dict(GITHUB_RUN_ATTEMPT="2"), None),
            (dict(CI_RESULT="failure"), None),
            (dict(HEAD_SHA="d" * 40), None),
            (dict(RUNS="124-1"), None),
            (dict(DEVELOPMENT_RUN="123-2\ntarget=development"), None),
        ]
        for changes, expected in cases:
            with self.subTest(changes=changes):
                result = subprocess.run(["bash", "-c", shell + check], text=True, capture_output=True,
                                        env=dict(os.environ, **env) | changes)
                self.assertEqual(result.returncode == 0, expected is not None, result.stderr)
                if expected:
                    self.assertIn(expected, result.stdout.splitlines())

    def test_azure_web_build_uses_stock_caddy(self):
        workflow = (ROOT / ".github/workflows/deploy.yml").read_text()
        self.assertIn("file: docker/production/web/Dockerfile\n          target: azure", workflow)
        self.assertNotIn("FAIRBOORU_CADDYFILE", workflow)
        dockerfile = (ROOT / "docker/production/web/Dockerfile").read_text()
        web = dockerfile.split("FROM caddy:$CADDY_VERSION-alpine AS site", 1)[1].split("FROM site AS production", 1)[0]
        self.assertIn("FROM site AS azure\nCOPY docker/azure/web.Caddyfile /etc/caddy/Caddyfile", web)
        self.assertNotIn("COPY --from=builder", web)

    def test_only_fixed_release_data(self):
        for target in c.TARGETS:
            valid = request(target)
            self.assertEqual(c.validate(valid, target), valid)
            for override in ({"target": "other"}, {"run": "../../x"}, {"revision": "latest"},
                             {"script": "echo bad"}, {"run": "2-0"}):
                with self.assertRaises(ValueError):
                    c.validate(valid | override, target)
        with self.assertRaises(ValueError):
            c.validate(request("prod") | {"images": {}}, "prod")
        invalid = request()
        invalid["images"]["app"]["digest"] += ":latest"
        with self.assertRaises(ValueError):
            c.validate(invalid, "dev")
        self.assertGreater(c.order("20-1"), c.order("9-2"))

    def test_no_configuration_or_environment_injection(self):
        for value in ("X=abc\nX=foo", "X=a$HOME", "X=a b", "X=a\nnot-an-assignment"):
            with self.assertRaises(ValueError):
                c.parse_env(value)
        for env in (config() | {"COMPOSE_FILE": "/etc/shadow"}, config("prod"),
                    config() | {"SMTP_RELAY": "smtp-relay.gmail.com"}, c.template("dev"),
                    config() | {"SITE_DOMAINS": "fairbooru.org"}):
            with self.assertRaises(ValueError):
                c.check_config("dev", env)
        with self.assertRaises(ValueError):
            c.check_config("prod", config("prod") | {"S3_BUCKET": "disabled"})
        with self.assertRaises(ValueError):
            c.env_text({"PGPASSWORD": "x\nEXTRA=1"})

    def test_no_storage_secrets_cross_environments(self):
        for target in c.TARGETS:
            reads = []
            files, pg = c.credentials(target, config(target), lambda key: reads.append(key) or secret(key))
            self.assertEqual(pg, "x@foo")
            self.assertTrue(all(key == c.GOOGLE or key.startswith("fairbooru-" + c.TARGETS[target] + "-")
                                for key in reads))
            self.assertNotIn(".web.secrets.env", files)
            self.assertNotIn("GOOGLE_WORKSPACE_CLIENT_SECRET", files[".secrets.env"])
            self.assertEqual("storage/identity" in files, target == "dev")
            expected = {f"fairbooru-production-{suffix}" for suffix in c.S3.values()} if target == "prod" else set()
            self.assertEqual({key for key in reads if "s3-" in key}, expected)
            self.assertFalse(any("web-s3-" in key for key in provision.allowlist(target)))
            for key, suffix in c.S3.items():
                value = f"fairbooru-production-{suffix}" if target == "prod" else "disabled"
                self.assertIn(f"{key}={value}", files[".secrets.env"].splitlines())
            self.assertFalse(any("smtp" in key for key in reads))
            self.assertEqual(c.parse_env(c.env_text(config(target))), config(target))

    def test_production_requires_both_application_storage_keys(self):
        for suffix in c.S3.values():
            with self.subTest(suffix=suffix), self.assertRaisesRegex(ValueError, "placeholder"):
                c.credentials("prod", config("prod"),
                              lambda name: "disabled" if name.endswith(suffix) else secret(name))

    def test_legacy_vault_sentinel_is_never_activated(self):
        marker = "__FAIRBOORU_FILL_ME__"
        for target in c.TARGETS:
            with self.assertRaisesRegex(ValueError, "placeholder"):
                c.credentials(target, config(target), lambda name: marker if name == c.GOOGLE else secret(name))
        with tempfile.TemporaryDirectory() as tmp, patch("provision.inventory") as listings, \
                patch("provision.value", return_value=marker), patch("provision.az") as write, patch("builtins.print"):
            listings.return_value = {c.GOOGLE: {"enabled": True}}
            provision.transfer({"developmentVaultName": "dev", "productionVaultName": "prod"}, Path(tmp))
            write.assert_not_called()

    def test_existing_ecto_urls_work_for_migration_and_release(self):
        for target in c.TARGETS:
            url = "ecto://philomena:x%40foo@postgres:5432/philomena"
            settings = config(target) | c.database(url, "x@foo")
            files, _ = c.credentials(target, settings,
                                     lambda key: url if key.endswith("-database-url") else secret(key))
            self.assertIn("DATABASE_URL=" + url, files[".secrets.env"].splitlines())

        for url in ("ecto://u:pw@remote/db", "ecto://u:pw@postgres:5433/db",
                    "ecto://u:pw@postgres/db?host=remote", "ecto://u:other@postgres/db",
                    "https://u:pw@postgres/db"):
            with self.assertRaises(ValueError):
                c.database(url, "pw")

    def test_bootstrap_blob_request_includes_utc_date(self):
        data = {"storageAccountName": "fbexample", "developmentVaultName": "dev",
                "productionVaultName": "prod"}
        script = provision.installer(data, "age1" + "a" * 58, "1" * 64)
        source = script.split("python3 - <<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
        compile(source, "bootstrap", "exec")
        self.assertIn('"x-ms-date":formatdate(usegmt=True)', source)

    def test_database_secret_and_user_must_match(self):
        with self.assertRaises(ValueError):
            c.credentials("dev", config() | {"PGUSER": "other"}, secret)
        with self.assertRaises(ValueError):
            c.database("postgres://user:pw@remote/db", "pw")
        with self.assertRaises(ValueError):
            c.database("postgres://user:pw@postgres/db?host=other", "pw")

    @unittest.skipUnless(os.name == "posix" and shutil.which("flock"), "requires Linux file locking")
    def test_operator_upgrade_requires_known_idle_host_and_preserves_rollback(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        scripts = base / "scripts"
        policy = base / "policy"
        scripts.mkdir()
        policy.mkdir()
        (policy / "prod-approved").touch()
        for name in ("contract.py", "cloud.py"):
            shutil.copyfile(ROOT / "scripts/azure" / name, scripts / name)
        source = (ROOT / "scripts/azure/host.py").read_bytes()
        old = scripts / "host.py"
        old.write_bytes(b"local changes")
        actor = policy / "prod-github-actor"
        with patch("provision.ORIGINAL_HOST", c.checksum(old)):
            script = provision.promotion_installer("42", source)
        for path, local in (("/opt/fairbooru/scripts/azure", scripts), ("/etc/fairbooru", policy),
                            ("/run/fairbooru.lock", base / "lock"), ("/srv/fairbooru/prod", base / "prod")):
            script = script.replace(path, str(local))

        def install(ok):
            result = subprocess.run(["sh"], input=script, text=True, capture_output=True)
            self.assertEqual(result.returncode == 0, ok, result.stderr)

        old.write_bytes(b"unreviewed changes")
        install(False)
        self.assertEqual(old.read_bytes(), b"unreviewed changes")
        old.write_bytes(b"local changes")
        (policy / "promote-123-1").touch()
        install(False)
        self.assertFalse(actor.exists())
        (policy / "promote-123-1").unlink()
        install(True)
        install(True)
        self.assertEqual(old.read_bytes(), source)
        self.assertEqual((policy / "host.py.before-github").read_bytes(), b"local changes")
        self.assertEqual(actor.read_text().strip(), "42")
        actor.write_text("99")
        install(False)
        self.assertEqual(actor.read_text(), "99")

    def test_secret_transfer_is_scoped_and_does_not_overwrite(self):
        self.assertEqual(set(provision.allowlist("dev")) & set(provision.allowlist("prod")), {c.GOOGLE})
        with tempfile.TemporaryDirectory() as tmp, patch("provision.inventory") as listings, \
                patch("provision.value", side_effect=["old", "different"]), patch("provision.az") as write:
            listings.return_value = {c.GOOGLE: {"enabled": True}, "janny-secret": {"enabled": True}}
            with self.assertRaisesRegex(ValueError, "Different destination"):
                provision.transfer({"developmentVaultName": "dev"}, Path(tmp))
            write.assert_not_called()

    def test_blob_host_must_be_azure(self):
        with patch("cloud.settings", return_value={"storageAccountName": "a.com/path"}), \
                patch("cloud.token") as token:
            with self.assertRaises(ValueError):
                cloud.read_blob("dev-config", "runtime.env")
            token.assert_not_called()

    def test_publish_production_uses_no_image_transport(self):
        env = dict(TARGET="production", ACCOUNT="fbtest", GITHUB_RUN_ID="123", GITHUB_RUN_ATTEMPT="1",
                   REVISION="c" * 40, DEVELOPMENT_RUN="122-1")
        with tempfile.TemporaryDirectory() as tmp, patch("publish.time.sleep"), \
                patch("publish.subprocess.run") as run, patch("publish.az_blob") as az, \
                patch("publish.subprocess.check_output", return_value=env["REVISION"]), \
                patch.dict(os.environ, env | {"GITHUB_STEP_SUMMARY": tmp + "/summary"}):
            Path(tmp, "status.json").write_text(json.dumps({"release": request("prod"), "healthy": True}))
            publish.publish(Path(tmp))
            self.assertEqual(json.loads(Path(tmp, "desired.json").read_bytes()), request("prod"))
            self.assertEqual([m.args[2] for m in az.call_args_list], ["prod-releases", "prod-status"])
            run.assert_not_called()


class Host(unittest.TestCase):
    def setUp(self):
        self.disk = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.dir = self.disk / "dev"
        self.dir.mkdir()
        for name in ("DATA", "POLICY", "GUARD", "RUN"):
            self.enterContext(patch.object(host, name, self.disk))
        self.enterContext(patch("builtins.print"))
        self.req = request()
        self.previous = {"request": self.req, "config": config(), "images": self.req["images"], "ids": {}}
        (self.disk / "dev-approved").touch()
        self.read = self.enterContext(patch("cloud.read_blob", return_value=c.env_text(config())))
        self.put = self.enterContext(patch("cloud.put_blob"))
        for name in ("start", "start_data", "render", "preflight", "prune", "backup", "compose",
                     "import_images", "check_images", "health"):
            setattr(self, name, self.enterContext(patch.object(host, name)))
        self.render.return_value = "mock-password"
        self.import_images.return_value = dict(self.previous)

    def test_backup_failure_restarts_prior_without_migrating(self):
        self.backup.side_effect = RuntimeError()
        with self.assertRaises(RuntimeError):
            host.deploy("dev", self.req, self.previous)
        self.start.assert_called_once_with("dev", self.previous)
        self.assertFalse((self.dir / "interrupted").exists())
        self.assertEqual([m.args[1] for m in self.compose.call_args_list], ["run", "stop"])
        self.assertNotIn("mock-password", self.compose.call_args_list[0].args)

    def test_interrupted_migration_blocks_replay(self):
        self.compose.side_effect = [None, None, RuntimeError(), None]
        with self.assertRaises(RuntimeError):
            host.deploy("dev", self.req, self.previous)
        self.assertTrue((self.dir / "interrupted").exists())
        self.assertEqual(self.compose.call_args.args[1], "stop")
        self.start.assert_not_called()
        with self.assertRaises(ValueError):
            host.sync("dev")

    def test_preflight_failure_does_not_stop_services(self):
        self.preflight.side_effect = RuntimeError()
        with self.assertRaises(RuntimeError):
            host.deploy("dev", self.req, self.previous)
        self.compose.assert_not_called()
        self.assertFalse((self.dir / "interrupted").exists())

    def test_promote_only_verified_approved_current_release(self):
        (self.dir / "active.json").write_text(json.dumps(self.previous))
        promote = request("prod") | {"promote": self.req["run"]}
        with self.assertRaises(ValueError):
            host.promotion(promote)
        (self.disk / "promote-123-1").touch()
        with self.assertRaises(ValueError):
            host.promotion(request("prod"))
        with self.assertRaises(ValueError):
            host.promotion(promote | {"revision": "d" * 40})
        self.assertEqual(host.promotion(promote), self.previous)
        self.health.assert_called_once()
        self.check_images.assert_called_once()

    def github_promotion(self):
        (self.dir / "active.json").write_text(json.dumps(self.previous))
        (self.disk / "prod-github-actor").write_text("42\n")
        self.dispatch = dict(id=124, run_attempt=1, event="workflow_dispatch", path=".github/workflows/deploy.yml",
                             actor={"id": 42}, triggering_actor={"id": 42}, status="in_progress",
                             repository={"id": 1488588876}, head_repository={"id": 1488588876},
                             head_branch="master", head_sha=self.req["revision"])
        self.job = dict(name="Promote development 123-1 to production", status="in_progress")
        self.master = {"sha": self.req["revision"]}
        endpoints = {"actions/runs/124": self.dispatch,
                     "actions/runs/124/attempts/1/jobs": {"jobs": [self.job]},
                     "git/ref/heads/master": {"object": self.master}}
        self.enterContext(patch.object(host, "github", side_effect=endpoints.__getitem__))
        return request("prod") | {"run": "124-1", "promote": "123-1"}

    def test_manual_dispatch_promotes_only_the_active_healthy_build(self):
        promote = self.github_promotion()
        self.assertEqual(host.promotion(promote), self.previous)
        self.check_images.assert_called_once_with("dev", self.previous)
        self.health.assert_called_once_with("dev", self.previous)
        self.health.side_effect = RuntimeError()
        with self.assertRaises(RuntimeError):
            host.promotion(promote)
        (self.dir / "interrupted").touch()
        with self.assertRaises(ValueError):
            host.promotion(promote)

    def test_github_policy_rejects_other_callers_events_and_stale_releases(self):
        promote = self.github_promotion()
        (self.disk / "promote-123-1").touch()  # Leftover manual approvals cannot override the policy.
        for field, value in (("actor", {"id": 99}), ("triggering_actor", {"id": 99}),
                             ("id", 111), ("event", "workflow_run"), ("path", ".github/workflows/ci.yml"),
                             ("head_repository", {"id": 999}), ("head_branch", "topic"),
                             ("head_sha", "d" * 40), ("status", "completed"), ("run_attempt", 2)):
            with self.subTest(field=field), patch.dict(self.dispatch, {field: value}), self.assertRaises(ValueError):
                host.promotion(promote)
        for changes in ({"status": "completed"}, {"name": "Request verified development release"},
                        {"name": "Promote development 122-1 to production"}):
            with self.subTest(changes=changes), patch.dict(self.job, changes), self.assertRaises(ValueError):
                host.promotion(promote)
        with self.assertRaises(ValueError):
            host.promotion(promote | {"run": "124-2"})
        with patch.dict(self.master, sha="d" * 40), self.assertRaises(ValueError):
            host.promotion(promote)
        with patch.object(host, "github", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            host.promotion(promote)
        (self.disk / "prod-github-actor").write_text("")
        with self.assertRaises(ValueError):
            host.promotion(promote)
        self.check_images.assert_not_called()
        self.health.assert_not_called()

    def test_retry_status_without_redeploying(self):
        self.read.return_value = json.dumps(self.req)
        self.put.side_effect = [RuntimeError(), None]
        with patch("host.deploy") as deploy:
            with self.assertRaises(RuntimeError):
                host.sync("dev")
            self.assertTrue((self.dir / "pending.json").exists())
            host.sync("dev")
            deploy.assert_called_once()
            self.assertEqual(self.put.call_count, 2)
            self.assertFalse((self.dir / "pending.json").exists())

    def test_reboot_restores_active_release_without_new_request(self):
        (self.dir / "active.json").write_text(json.dumps(self.previous))
        self.read.return_value = None
        host.sync("dev")
        self.check_images.assert_called_once()
        self.preflight.assert_called_once()
        self.start.assert_called_once_with("dev", self.previous)

    def test_docker_restart_recovers_without_host_reboot(self):
        (self.dir / "active.json").write_text(json.dumps(self.previous))
        (self.dir / "booted").write_text("1" * 32)
        self.read.return_value = None
        with patch("host.docker_invocation", return_value="1" * 32):
            host.sync("dev")
            self.start.assert_not_called()
        with patch("host.docker_invocation", return_value="2" * 32):
            host.sync("dev")
            self.start.assert_called_once_with("dev", self.previous)

    def test_fresh_install_only_records_healthy_release(self):
        host.deploy("dev", self.req, None)
        self.backup.assert_not_called()
        self.start.assert_called_once()
        self.assertEqual(host.record(self.dir / "active.json"), self.previous)
        self.assertFalse((self.dir / "interrupted").exists())


if __name__ == "__main__":
    unittest.main()
