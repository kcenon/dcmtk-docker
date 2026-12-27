"""Unit tests for scripts/wait-for-pacs.sh without requiring DCMTK or Docker."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "wait-for-pacs.sh"


class WaitForPacsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        self.bindir = self.path / "bin"
        self.bindir.mkdir()
        self.calls = self.path / "echoscu_calls.jsonl"
        self.attempt_file = self.path / "attempt"

        for tool in ("awk", "bash", "cat", "dirname", "env", "grep", "mktemp", "python3", "rm", "sed", "seq", "sleep"):
            src = shutil.which(tool)
            if src and not (self.bindir / tool).exists():
                (self.bindir / tool).symlink_to(src)

        fake_echo = self.bindir / "echoscu"
        fake_echo.write_text(
            f"#!{sys.executable}\n"
            "import json, os, sys\n"
            "from pathlib import Path\n"
            "with open(os.environ['ECHOSCU_CALLS'], 'a') as f:\n"
            "    f.write(json.dumps(sys.argv[1:]) + '\\n')\n"
            "fail_until = int(os.environ.get('FAIL_UNTIL', '0'))\n"
            "af = Path(os.environ['ATTEMPT_FILE'])\n"
            "n = int(af.read_text()) + 1 if af.exists() else 1\n"
            "af.write_text(str(n))\n"
            "if n <= fail_until:\n"
            "    sys.stderr.write('E: Connection refused\\n')\n"
            "    sys.exit(1)\n"
            "sys.exit(0)\n"
        )
        fake_echo.chmod(0o755)

        self.certs = self.path / "certs"
        self.certs.mkdir()
        for name in ("client-key.pem", "client-cert.pem", "ca-cert.pem"):
            (self.certs / name).write_text("dummy\n")

        self.env = {
            "PATH": str(self.bindir),
            "ECHOSCU_CALLS": str(self.calls),
            "ATTEMPT_FILE": str(self.attempt_file),
            "TLS_CERT_DIR": str(self.certs),
        }

    def run_wait(self, *args, extra_env=None):
        env = dict(self.env)
        if extra_env:
            env.update(extra_env)
        proc = subprocess.run(
            ["bash", str(SCRIPT), *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        calls = (
            [json.loads(line) for line in self.calls.read_text().splitlines()]
            if self.calls.exists()
            else []
        )
        return proc, calls

    def test_cleartext_always_passes_calling_ae(self):
        proc, calls = self.run_wait("pacs-server", "11112", "DCMTK_PACS", "2", "0")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(calls, [["-aet", "TEST_SCU", "-aec", "DCMTK_PACS", "pacs-server", "11112"]])

        self.calls.unlink()
        self.attempt_file.unlink()
        proc2, calls2 = self.run_wait(
            "pacs-server", "11112", "DCMTK_PACS", "2", "0",
            extra_env={"AE_TITLE_SCU": "CUSTOM_SCU"},
        )
        self.assertEqual(proc2.returncode, 0, proc2.stdout + proc2.stderr)
        self.assertEqual(calls2, [["-aet", "CUSTOM_SCU", "-aec", "DCMTK_PACS", "pacs-server", "11112"]])

    def test_tls_enabled_with_certs_passes_mtls_flags(self):
        proc, calls = self.run_wait(
            "pacs-server", "12012", "DCMTK_PACS", "2", "0",
            extra_env={"TLS_ENABLED": "true"},
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(
            calls,
            [[
                "+tls", str(self.certs / "client-key.pem"), str(self.certs / "client-cert.pem"),
                "+cf", str(self.certs / "ca-cert.pem"), "-rc",
                "-aet", "TEST_SCU", "-aec", "DCMTK_PACS", "pacs-server", "12012",
            ]],
        )

    def test_tls_enabled_missing_certs_fails_closed_without_cleartext_probe(self):
        empty_certs = self.path / "empty-certs"
        empty_certs.mkdir()
        proc, calls = self.run_wait(
            "pacs-server", "11112", "DCMTK_PACS", "2", "0",
            extra_env={"TLS_ENABLED": "true", "TLS_CERT_DIR": str(empty_certs)},
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(calls, [])
        self.assertIn("client TLS material missing", proc.stderr)

    def test_no_tls_flag_and_mwl_server_stay_cleartext_with_aet(self):
        proc_mwl, calls_mwl = self.run_wait(
            "mwl-server", "11112", "DCMTK_WLM", "2", "0",
            extra_env={"TLS_ENABLED": "true"},
        )
        self.assertEqual(proc_mwl.returncode, 0, proc_mwl.stdout + proc_mwl.stderr)
        self.assertEqual(calls_mwl, [["-aet", "TEST_SCU", "-aec", "DCMTK_WLM", "mwl-server", "11112"]])

        self.calls.unlink()
        self.attempt_file.unlink()
        proc_flag, calls_flag = self.run_wait(
            "--no-tls", "pacs-server", "11112", "DCMTK_PACS", "2", "0",
            extra_env={"TLS_ENABLED": "true"},
        )
        self.assertEqual(proc_flag.returncode, 0, proc_flag.stdout + proc_flag.stderr)
        self.assertEqual(calls_flag, [["-aet", "TEST_SCU", "-aec", "DCMTK_PACS", "pacs-server", "11112"]])

    def test_retry_succeeds_after_transient_failure(self):
        proc, calls = self.run_wait(
            "pacs-server", "11112", "DCMTK_PACS", "3", "0",
            extra_env={"FAIL_UNTIL": "1"},
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(len(calls), 2)
        self.assertIn("attempt 2/3", proc.stdout)


if __name__ == "__main__":
    unittest.main()
