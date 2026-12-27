"""Unit tests for scripts/healthcheck-pacs.sh without Docker or DCMTK."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "healthcheck-pacs.sh"


class HealthcheckPacsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        self.bindir = self.path / "bin"
        self.bindir.mkdir()
        self.calls = self.path / "calls.jsonl"

        for tool in ("bash", "grep"):
            src = shutil.which(tool)
            if src and not (self.bindir / tool).exists():
                (self.bindir / tool).symlink_to(src)

        for name in ("echoscu", "nc"):
            stub = self.bindir / name
            stub.write_text(
                f"#!{sys.executable}\n"
                "import json, os, sys\n"
                "with open(os.environ['HC_CALLS'], 'a') as f:\n"
                f"    f.write(json.dumps([{name!r}] + sys.argv[1:]) + '\\n')\n"
            )
            stub.chmod(0o755)

        openssl_stub = self.bindir / "openssl"
        openssl_stub.write_text(
            f"#!{sys.executable}\n"
            "import json, os, sys\n"
            "args = sys.argv[1:]\n"
            "if args and args[0] == 'x509':\n"
            "    sys.stdout.write(os.environ.get('FAKE_SAN', ''))\n"
            "    sys.exit(0)\n"
            "with open(os.environ['HC_CALLS'], 'a') as f:\n"
            "    f.write(json.dumps(['openssl'] + args) + '\\n')\n"
        )
        openssl_stub.chmod(0o755)

        self.server_certs = self.path / "certs"
        self.client_certs = self.path / "client-certs"
        self.server_certs.mkdir()
        self.client_certs.mkdir()
        for fname in ("ca-cert.pem", "client-cert.pem", "client-key.pem"):
            (self.client_certs / fname).write_text("dummy\n")
        (self.server_certs / "server-cert.pem").write_text("dummy\n")

        self.cfg = self.path / "dcmqrscp.cfg"
        self.env = {
            "PATH": str(self.bindir),
            "HC_CALLS": str(self.calls),
            "AE_TITLE": "DCMTK_PACS",
            "DICOM_PORT": "11112",
            "TLS_ENABLED": "false",
            "TLS_CERT_DIR": str(self.server_certs),
            "TLS_CLIENT_CERT_DIR": str(self.client_certs),
            "PACS_CFG": str(self.cfg),
            "CONFIG_TEMPLATE": "/etc/dcmtk/dcmqrscp-primary.cfg.template",
        }

    def run_hc(self, overrides=None):
        env = dict(self.env)
        if overrides:
            env.update(overrides)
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

    def test_permissive_cleartext_uses_echoscu(self):
        self.cfg.write_text("AETable BEGIN\nDCMTK_PACS /dicom/db/DCMTK_PACS RW (200, 1024mb) ANY\nAETable END\n")
        proc, calls = self.run_hc()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [["echoscu", "-aec", "DCMTK_PACS", "localhost", "11112"]])

    def test_restricted_cleartext_uses_nc(self):
        self.cfg.write_text("AETable BEGIN\nDCMTK_PACS /dicom/db/DCMTK_PACS RW (200, 1024mb) all_peers\nAETable END\n")
        proc, calls = self.run_hc()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [["nc", "-z", "localhost", "11112"]])

        self.calls.unlink()
        self.cfg.unlink()
        proc2, calls2 = self.run_hc({
            "CONFIG_TEMPLATE": "/etc/dcmtk/dcmqrscp-primary-restricted.cfg.template",
        })
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        self.assertEqual(calls2, [["nc", "-z", "localhost", "11112"]])

    def test_tls_missing_certs_fails_closed(self):
        empty_dir = self.path / "empty-client-certs"
        empty_dir.mkdir()
        proc, calls = self.run_hc({
            "TLS_ENABLED": "true",
            "TLS_CLIENT_CERT_DIR": str(empty_dir),
        })
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(calls, [])

    def test_tls_dns_localhost_verifies_hostname(self):
        proc, calls = self.run_hc({
            "TLS_ENABLED": "true",
            "FAKE_SAN": "X509v3 Subject Alternative Name:\n    DNS:pacs-server, DNS:localhost, IP Address:127.0.0.1\n",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [[
            "openssl", "s_client",
            "-connect", "localhost:11112",
            "-servername", "localhost",
            "-verify_hostname", "localhost",
            "-CAfile", str(self.client_certs / "ca-cert.pem"),
            "-cert", str(self.client_certs / "client-cert.pem"),
            "-key", str(self.client_certs / "client-key.pem"),
            "-verify_return_error",
        ]])

    def test_tls_ip_only_verifies_ip(self):
        proc, calls = self.run_hc({
            "TLS_ENABLED": "true",
            "FAKE_SAN": "X509v3 Subject Alternative Name:\n    IP Address:127.0.0.1\n",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [[
            "openssl", "s_client",
            "-connect", "127.0.0.1:11112",
            "-verify_ip", "127.0.0.1",
            "-CAfile", str(self.client_certs / "ca-cert.pem"),
            "-cert", str(self.client_certs / "client-cert.pem"),
            "-key", str(self.client_certs / "client-key.pem"),
            "-verify_return_error",
        ]])

    def test_tls_custom_san_uses_verify_return_error_only(self):
        proc, calls = self.run_hc({
            "TLS_ENABLED": "true",
            "FAKE_SAN": "X509v3 Subject Alternative Name:\n    DNS:custom-pacs.internal\n",
        })
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(calls, [[
            "openssl", "s_client",
            "-connect", "localhost:11112",
            "-CAfile", str(self.client_certs / "ca-cert.pem"),
            "-cert", str(self.client_certs / "client-cert.pem"),
            "-key", str(self.client_certs / "client-key.pem"),
            "-verify_return_error",
        ]])

    def test_tls_prefix_lookalike_san_does_not_false_match(self):
        for san in (
            "X509v3 Subject Alternative Name:\n    DNS:localhost.localdomain\n",
            "X509v3 Subject Alternative Name:\n    IP Address:127.0.0.10\n",
        ):
            with self.subTest(san=san):
                self.calls.unlink(missing_ok=True)
                proc, calls = self.run_hc({
                    "TLS_ENABLED": "true",
                    "FAKE_SAN": san,
                })
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertEqual(calls, [[
                    "openssl", "s_client",
                    "-connect", "localhost:11112",
                    "-CAfile", str(self.client_certs / "ca-cert.pem"),
                    "-cert", str(self.client_certs / "client-cert.pem"),
                    "-key", str(self.client_certs / "client-key.pem"),
                    "-verify_return_error",
                ]])


if __name__ == "__main__":
    unittest.main()
