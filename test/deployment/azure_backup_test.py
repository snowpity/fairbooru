"""Exercise backup failure paths without cloud access or a live database."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/azure"))
import backup


class BackupTest(unittest.TestCase):
    def setUp(self):
        self.recipient = "age1" + "q" * 58
        self.container = "a" * 64
        self.enterContext(patch.object(backup, "settings", return_value={"backupRecipient": self.recipient}))
        self.enterContext(patch.object(backup, "TemporaryDirectory", side_effect=lambda **kw: tempfile.TemporaryDirectory()))
        self.enterContext(patch("builtins.print"))
        self.upload = self.enterContext(patch.object(backup, "put_blob"))
        self.run = self.enterContext(patch.object(subprocess, "run", side_effect=self.command))
        self.spawn = self.enterContext(patch.object(subprocess, "Popen"))
        self.dump = self.spawn.return_value.__enter__.return_value
        self.dump.wait.return_value = 0
        self.dump.poll.return_value = 0

    def command(self, args, **options):
        if args[:2] == ["docker", "ps"]:
            return subprocess.CompletedProcess(args, 0, self.container + "\n")
        if args[0] == "age":
            self.assertEqual(args, ["age", "--encrypt", "--recipient", self.recipient])
            self.assertIs(options["stdin"], self.dump.stdout)
            options["stdout"].write(b"encrypted dump")
        else:
            self.assertEqual(args, ["/usr/local/sbin/fairbooru-check-data"])

    def test_scopes_dump_and_ciphertext_to_selected_environment(self):
        for target in ("dev", "prod"):
            with self.subTest(target=target):
                self.upload.side_effect = lambda _, __, archive: self.assertEqual(archive.read_bytes(), b"encrypted dump")
                backup.backup(target)
                self.assertIn(f"label=com.docker.compose.project=fairbooru-{target}", self.run.call_args_list[-2].args[0])
                self.assertIn("label=com.docker.compose.service=postgres", self.run.call_args_list[-2].args[0])
                args = self.spawn.call_args.args[0]
                self.assertIn(self.container, args)
                self.assertIn("pg_dump --format=custom", args[-1])
                self.assertIn('"$POSTGRES_DB"', args[-1])
                container, blob, archive = self.upload.call_args.args
                self.assertEqual(container, f"{target}-backups")
                self.assertRegex(blob, r"^postgres/\d{8}T\d{6}Z-[0-9a-f]{32}\.dump\.age$")
                self.assertFalse(archive.exists())

    def test_missing_or_ambiguous_database_stops_before_dump(self):
        for self.container in ("", "a" * 64 + "\n" + "b" * 64):
            with self.assertRaises(ValueError):
                backup.backup("dev")
        self.spawn.assert_not_called()
        self.upload.assert_not_called()

    def test_invalid_target_or_recipient_stops_before_access(self):
        with self.assertRaises(ValueError):
            backup.backup("../prod")
        backup.settings.return_value["backupRecipient"] = "placeholder"
        with self.assertRaises(ValueError):
            backup.backup("dev")
        self.run.assert_not_called()

    def test_incomplete_dump_never_uploaded_even_if_age_succeeded(self):
        self.dump.wait.return_value = 1
        with self.assertRaises(ValueError):
            backup.backup("prod")
        self.upload.assert_not_called()

    def test_encryption_failure_kills_dump(self):
        self.run.side_effect = [None, subprocess.CompletedProcess([], 0, self.container), subprocess.CalledProcessError(1, "age")]
        self.dump.poll.return_value = None
        with self.assertRaises(subprocess.CalledProcessError):
            backup.backup("dev")
        self.dump.kill.assert_called_once()
        self.upload.assert_not_called()

    def test_upload_failure_blocks_caller_and_cleans_archive(self):
        self.upload.side_effect = OSError("unable to upload")
        with self.assertRaises(OSError):
            backup.backup("prod")
        self.assertFalse(self.upload.call_args.args[2].exists())


if __name__ == "__main__":
    unittest.main()
