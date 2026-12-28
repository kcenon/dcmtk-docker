"""Unit tests for scripts/healthcheck-container.sh without Docker or DCMTK."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "healthcheck-container.sh"


class HealthcheckContainerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        self.bindir = self.path / "bin"
        self.bindir.mkdir()
        self.calls = self.path / "calls.jsonl"

        for tool in ("bash", "dirname"):
            src = shutil.which(tool)
            if src and not (self.bindir / tool).exists():
                (self.bindir / tool).symlink_to(src)

        for name in ("healthcheck-pacs.sh", "echoscu"):
            stub = self.bindir / name
            stub.write_text(
                f"#!{sys.executable}\n"
                "import json, os, sys\n"
                "with open(os.environ['HC_CALLS'], 'a') as f:\n"
                f"    f.write(json.dumps([{name!r}] + sys.argv[1:]) + '\\n')\n"
            )
            stub.chmod(0o755)

        self.client_certs = self.path / "client-certs"
        self.client_certs.mkdir()
        for fname in ("ca-cert.pem", "client-cert.pem", "client-key.pem"):
            (self.client_certs / fname).write_text("dummy\n")

        self.ready_file = self.path / "dcmtk-test-client.ready"
        self.base_env = {
            "PATH": str(self.bindir),
            "HC_CALLS": str(self.calls),
            "AE_TITLE": "DCMTK_PACS",
            "DICOM_PORT": "11112",
            "TLS_ENABLED": "false",
            "TLS_CLIENT_CERT_DIR": str(self.client_certs),
            "TEST_CLIENT_READY_FILE": str(self.ready_file),
        }

    def run_hc(self, overrides=None, drop_keys=()):
        env = dict(self.base_env)
        if overrides:
            env.update(overrides)
        for key in drop_keys:
            env.pop(key, None)
        self.calls.unlink(missing_ok=True)
        proc = subprocess.run(
            ["bash", str(SCRIPT)],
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

    def test_default_and_pacs_server_delegate_to_healthcheck_pacs(self):
        proc_default, calls_default = self.run_hc(drop_keys=("ROLE",))
        self.assertEqual(proc_default.returncode, 0, proc_default.stderr)
        self.assertEqual(calls_default, [["healthcheck-pacs.sh"]])

        proc_pacs, calls_pacs = self.run_hc({"ROLE": "pacs-server"})
        self.assertEqual(proc_pacs.returncode, 0, proc_pacs.stderr)
        self.assertEqual(calls_pacs, [["healthcheck-pacs.sh"]])

    def test_storescp_cleartext_invokes_echoscu(self):
        proc, calls = self.run_hc({
            "ROLE": "storescp",
            "AE_TITLE": "STORE_SCP",
            "DICOM_PORT": "11114",
            "TLS_ENABLED": "false",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            calls,
            [["echoscu", "-aet", "HEALTHCHECK", "-aec", "STORE_SCP", "localhost", "11114"]],
        )

    def test_storescp_tls_invokes_mtls_echoscu_and_fails_closed_without_certs(self):
        proc, calls = self.run_hc({
            "ROLE": "storescp",
            "AE_TITLE": "STORE_SCP",
            "DICOM_PORT": "11112",
            "TLS_ENABLED": "true",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            calls,
            [[
                "echoscu",
                "+tls",
                str(self.client_certs / "client-key.pem"),
                str(self.client_certs / "client-cert.pem"),
                "+cf",
                str(self.client_certs / "ca-cert.pem"),
                "-rc",
                "-aet",
                "HEALTHCHECK",
                "-aec",
                "STORE_SCP",
                "localhost",
                "11112",
            ]],
        )

        empty_certs = self.path / "empty-certs"
        empty_certs.mkdir()
        fail_proc, fail_calls = self.run_hc({
            "ROLE": "storescp",
            "AE_TITLE": "STORE_SCP",
            "TLS_ENABLED": "true",
            "TLS_CLIENT_CERT_DIR": str(empty_certs),
        })
        self.assertNotEqual(fail_proc.returncode, 0)
        self.assertEqual(fail_calls, [])

    def test_worklist_invokes_cleartext_echoscu(self):
        proc, calls = self.run_hc({
            "ROLE": "worklist",
            "AE_TITLE": "DCMTK_WLM",
            "DICOM_PORT": "11115",
            "TLS_ENABLED": "true",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            calls,
            [["echoscu", "-aet", "HEALTHCHECK", "-aec", "DCMTK_WLM", "localhost", "11115"]],
        )

    def test_test_client_checks_ready_marker(self):
        fail_proc, fail_calls = self.run_hc({"ROLE": "test-client"})
        self.assertNotEqual(fail_proc.returncode, 0)
        self.assertEqual(fail_calls, [])

        self.ready_file.touch()
        ok_proc, ok_calls = self.run_hc({"ROLE": "test-client"})
        self.assertEqual(ok_proc.returncode, 0, ok_proc.stderr)
        self.assertEqual(ok_calls, [])

    def test_custom_role_exits_zero(self):
        proc, calls = self.run_hc({"ROLE": "custom"})
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [])

    def test_unknown_and_empty_role_fail_closed(self):
        for bad_role in ("", "unknown-role"):
            with self.subTest(role=bad_role):
                proc, calls = self.run_hc({"ROLE": bad_role})
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
