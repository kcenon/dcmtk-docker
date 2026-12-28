"""Exercise the CLI boundary without requiring a Docker daemon."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
LOAD_KEYS = (
    "LOAD_SMOKE_PARALLEL", "LOAD_SMOKE_REPEAT",
    "LOAD_SMOKE_TIMEOUT", "LOAD_SMOKE_FIND_REPS",
)


class PacsCliTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        shutil.copy(ROOT / "pacs.sh", self.path)
        (self.path / "docker").write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    print('healthy' if 'Health' in a[1] else 'running')
""")
        (self.path / "docker").chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if k not in LOAD_KEYS}
        self.env.update(PATH=str(self.path) + os.pathsep + os.environ['PATH'],
                        DOCKER_CALLS=str(self.path / "calls.jsonl"))

    def run_cli(self, suite="load-smoke", settings=None, args=()):
        self.env.update(settings or {})
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "test", suite, *args],
                              env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        return next(c for c in reversed(calls) if c[:2] == ["compose", "exec"])

    def test_unset_variables_do_not_override_container_defaults(self):
        self.assertEqual(self.run_cli(), ["compose", "exec", "-T", "test-client",
                                         "bash", "/tests/test-load-smoke.sh"])

    def test_all_four_settings_and_script_arguments_are_forwarded(self):
        values = dict(zip(LOAD_KEYS, ("4", "3", "17", "7")))
        call = self.run_cli(settings=values, args=("--verbose",))
        expected = ["compose", "exec", "-T"]
        for key in LOAD_KEYS:
            expected += ["-e", key + "=" + values[key]]
        self.assertEqual(call, expected + ["test-client", "bash", "/tests/test-load-smoke.sh", "--verbose"])

    def test_aggregate_suite_receives_settings_too(self):
        call = self.run_cli("all", {"LOAD_SMOKE_PARALLEL": "3"})
        self.assertEqual(call, ["compose", "exec", "-T", "-e", "LOAD_SMOKE_PARALLEL=3",
                                "test-client", "bash", "/tests/test-all.sh"])

    def test_values_are_literal_and_unrelated_variables_are_not_forwarded(self):
        value = '4 $(touch INJECTED); spaces *'
        call = self.run_cli(settings={"LOAD_SMOKE_PARALLEL": value,
                                      "LOAD_SMOKE_TIMEOUT": "",
                                      "LOAD_SMOKE_UNKNOWN": "ignore"})
        self.assertEqual(call, ["compose", "exec", "-T", "-e", "LOAD_SMOKE_PARALLEL=" + value,
                                "-e", "LOAD_SMOKE_TIMEOUT=", "test-client", "bash",
                                "/tests/test-load-smoke.sh"])
        self.assertFalse((self.path / "INJECTED").exists())

    def test_add_peer_rejects_reserved_duplicate_and_malformed_inputs(self):
        env_file = self.path / ".env"
        initial = "EXTRA_PEERS=existing=EX_AE:host1:11114\n"
        env_file.write_text(initial)
        invalid_cases = [
            ("all_peers", "EVIL", "evil.example", "104"),
            ("pacs2", "EVIL", "evil.example", "104"),
            ("test_client", "EVIL", "evil.example", "104"),
            ("store_scp", "EVIL", "evil.example", "104"),
            ("existing", "NEW_AE", "host2", "11115"),
            ("too_long_ae", "AE123456789012345", "host2", "11115"),
            ("bad_host_dash", "OK_AE", "-bad", "11115"),
            ("bad_host_dots", "OK_AE", "a..b", "11115"),
            ("port_zero", "OK_AE", "host2", "0"),
            ("port_high", "OK_AE", "host2", "65536"),
        ]
        for args in invalid_cases:
            with self.subTest(args=args):
                proc = subprocess.run(
                    ["bash", str(self.path / "pacs.sh"), "add-peer", *args],
                    env=self.env, capture_output=True, text=True, timeout=10,
                )
                self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertEqual(env_file.read_text(), initial)

    def _minimal_bin(self, with_echoscu=False):
        bindir = self.path / ("bin-host" if with_echoscu else "bin-container")
        bindir.mkdir(exist_ok=True)
        shutil.copy(self.path / "docker", bindir / "docker")
        for tool in ("awk", "basename", "bash", "cat", "chmod", "cp", "cut", "dirname", "env",
                     "grep", "head", "id", "mkdir", "python3", "rm", "sed", "sleep", "tr", "wc"):
            src = shutil.which(tool)
            if src and not (bindir / tool).exists():
                (bindir / tool).symlink_to(src)
        if with_echoscu:
            echo = bindir / "echoscu"
            echo.write_text("#!/usr/bin/env python3\nimport json, os, sys\n"
                            "with open(os.environ['DOCKER_CALLS'], 'a') as f:\n"
                            "    f.write(json.dumps(['HOST_ECHOSCU'] + sys.argv[1:]) + '\\n')\n")
            echo.chmod(0o755)
        return str(bindir)

    def test_test_waits_for_test_client_healthy_and_fails_when_unhealthy(self):
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "test", "echo"],
                              env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        waited = [c[3] for c in calls if c[:3] == ["compose", "ps", "-q"]]
        self.assertIn("test-client", waited)
        unhealthy = self.path / "docker"
        unhealthy.write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    if 'Health' in a[1]:
        print('starting' if 'test-client' in a[-1] else 'healthy')
    else:
        print('running')
""")
        unhealthy.chmod(0o755)
        (self.path / "calls.jsonl").unlink()
        env = dict(self.env, PACS_TEST_WAIT_TIMEOUT="1")
        fail = subprocess.run(["bash", str(self.path / "pacs.sh"), "test", "echo"],
                              env=env, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(fail.returncode, 0)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertFalse(any(c[:2] == ["compose", "exec"] for c in calls))

    def test_echo_resolves_default_port_and_all_four_scps(self):
        (self.path / ".env").write_text("PACS1_HOST_PORT=12112\n")
        env = dict(self.env, PATH=self._minimal_bin(with_echoscu=False))
        cases = [
            ([], "pacs-server", "11112", "DCMTK_PACS"),
            (["localhost", "11113"], "pacs-server-2", "11112", "DCMTK_PAC2"),
            (["127.0.0.1", "11114"], "storescp-receiver", "11112", "STORE_SCP"),
            (["localhost", "11115"], "mwl-server", "11112", "DCMTK_WLM"),
        ]
        for args, host, port, ae in cases:
            with self.subTest(args=args):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo", *args],
                                      env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
                exec_call = next(c for c in calls if c[:2] == ["compose", "exec"])
                self.assertEqual(exec_call, [
                    "compose", "exec", "-T", "test-client",
                    "echoscu", "-aet", "TEST_SCU", "-aec", ae, host, port,
                ])

        host_env = dict(self.env, PATH=self._minimal_bin(with_echoscu=True))
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo"],
                              env=host_env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertIn(["HOST_ECHOSCU", "-aet", "TEST_SCU", "-aec", "DCMTK_PACS", "localhost", "12112"], calls)

    def test_clean_data_dry_run_and_preserves_dicom_templates(self):
        data = self.path / "data"
        for sub in ("ct", "mr", "cr", "dicom-output", "received", "dicom-templates"):
            (data / sub).mkdir(parents=True)
            (data / sub / "sample.dcm").write_text("fixture")
        dry = subprocess.run(["bash", str(self.path / "pacs.sh"), "clean-data", "--dry-run"],
                             env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        self.assertIn("[dry-run]", dry.stdout)
        for sub in ("ct", "mr", "cr", "dicom-output", "received", "dicom-templates"):
            self.assertTrue((data / sub / "sample.dcm").exists())

        real = subprocess.run(["bash", str(self.path / "pacs.sh"), "clean-data"],
                              env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(real.returncode, 0, real.stdout + real.stderr)
        for sub in ("ct", "mr", "cr", "dicom-output", "received"):
            self.assertFalse((data / sub).exists())
        self.assertTrue((data / "dicom-templates" / "sample.dcm").exists())

    def test_status_prints_all_services_ports_and_aes(self):
        fake = self.path / "docker"
        fake.write_text("""#!/usr/bin/env python3
import os, sys
a = sys.argv[1:]
svcs = {
    'container-pacs-server': ('DCMTK_PACS', '11112'),
    'container-pacs-server-2': ('DCMTK_PAC2', '11113'),
    'container-storescp-receiver': ('STORE_SCP', '11114'),
    'container-mwl-server': ('DCMTK_WLM', '11115'),
    'container-test-client': ('TEST_SCU', ''),
}
if a == ['compose', 'ps', '-q']:
    print('\\n'.join(svcs))
elif a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    fmt, cid = a[1], a[-1]
    ae, port = svcs[cid]
    if 'Config.Env' in fmt:
        print('AE_TITLE=' + ae)
    elif 'NetworkSettings.Ports' in fmt:
        print(port)
    elif 'Health' in fmt:
        print('healthy')
    else:
        print('running')
""")
        fake.chmod(0o755)
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "status"],
                              env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        for token in ("SERVICE", "STATUS", "pacs-server", "pacs-server-2",
                      "storescp-receiver", "mwl-server", "test-client",
                      "DCMTK_PACS", "11112", "DCMTK_WLM", "11115", "healthy"):
            self.assertIn(token, proc.stdout)

    def test_valid_tests_accepts_tls_and_adhoc_cmove(self):
        for suite, script in (("tls", "/tests/test-tls.sh"),
                              ("adhoc-cmove", "/tests/test-adhoc-cmove.sh"),
                              ("protocol-coverage", "/tests/test-protocol-coverage.sh")):
            with self.subTest(suite=suite):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                self.assertEqual(
                    self.run_cli(suite),
                    ["compose", "exec", "-T", "test-client", "bash", script],
                )

    def test_add_peer_strips_quotes_and_fails_nonzero_when_unhealthy(self):
        env_file = self.path / ".env"
        env_file.write_text('EXTRA_PEERS="a=AE1:h1:11114"\n')
        unhealthy = self.path / "docker"
        unhealthy.write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    if 'Health' in a[1]:
        print('starting' if 'pacs-server-2' in a[-1] else 'healthy')
    else:
        print('running')
""")
        unhealthy.chmod(0o755)
        env = dict(self.env, PACS_RESTART_WAIT_TIMEOUT="1")
        proc = subprocess.run(
            ["bash", str(self.path / "pacs.sh"), "add-peer", "extra", "EX_AE", "h2", "11115"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn('EXTRA_PEERS="a=AE1:h1:11114 extra=EX_AE:h2:11115"\n', env_file.read_text())

        # Multi-peer .env must remain POSIX-sourceable and chain cleanly on a 3rd add-peer.
        sourced = subprocess.run(
            ["bash", "-c", 'set -euo pipefail; source "$1"; printf "%s" "${EXTRA_PEERS}"', "_", str(env_file)],
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(sourced.returncode, 0, sourced.stderr)
        self.assertEqual(sourced.stdout, "a=AE1:h1:11114 extra=EX_AE:h2:11115")

        proc2 = subprocess.run(
            ["bash", str(self.path / "pacs.sh"), "add-peer", "third", "TH_AE", "h3", "11116"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertNotEqual(proc2.returncode, 0, proc2.stdout + proc2.stderr)
        self.assertIn(
            'EXTRA_PEERS="a=AE1:h1:11114 extra=EX_AE:h2:11115 third=TH_AE:h3:11116"\n',
            env_file.read_text(),
        )

    def test_clean_pacs_storage_fails_nonzero_when_pacs_fails_restart(self):
        marker = self.path / "restarted"
        fake = self.path / "docker"
        fake.write_text(f"""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:2] == ['compose', 'restart']:
    Path({str(marker)!r}).touch()
elif a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    if 'Health' in a[1]:
        print('starting' if Path({str(marker)!r}).exists() and 'pacs-server' in a[-1] else 'healthy')
    else:
        print('running')
""")
        fake.chmod(0o755)
        env = dict(self.env, PACS_RESTART_WAIT_TIMEOUT="1")
        proc = subprocess.run(
            ["bash", str(self.path / "pacs.sh"), "test", "store"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertFalse(any(c[:2] == ["compose", "exec"] and "/tests/test-store.sh" in c for c in calls))

    def test_echo_uses_mtls_on_tls_stack_except_mwl(self):
        tls_env = dict(self.env, PATH=self._minimal_bin(with_echoscu=True))
        fake = Path(tls_env["PATH"].split(os.pathsep)[0]) / "docker"
        fake.write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    fmt, cid = ' '.join(a[1:-1]), a[-1]
    if 'Config.Env' in fmt:
        print('TLS_ENABLED=true' if cid == 'container-test-client' else 'ROLE=other')
    else:
        print('healthy' if 'Health' in fmt else 'running')
""")
        fake.chmod(0o755)
        tls_cases = [
            ([], "pacs-server", "11112", "DCMTK_PACS"),
            (["localhost", "11113"], "pacs-server-2", "11112", "DCMTK_PAC2"),
            (["127.0.0.1", "11114"], "storescp-receiver", "11112", "STORE_SCP"),
        ]
        for args, host, port, ae in tls_cases:
            with self.subTest(tls_args=args):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo", *args],
                                      env=tls_env, capture_output=True, text=True, timeout=10)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
                self.assertFalse(any(c and c[0] == "HOST_ECHOSCU" for c in calls))
                exec_call = next(c for c in calls if c[:2] == ["compose", "exec"])
                self.assertEqual(exec_call, [
                    "compose", "exec", "-T", "test-client", "echoscu",
                    "+tls", "/dicom/certs/client-key.pem", "/dicom/certs/client-cert.pem",
                    "+cf", "/dicom/certs/ca-cert.pem", "-rc",
                    "-aet", "TEST_SCU", "-aec", ae, host, port,
                ])

        (self.path / "calls.jsonl").unlink(missing_ok=True)
        wlm_proc = subprocess.run(
            ["bash", str(self.path / "pacs.sh"), "echo", "localhost", "11115"],
            env=tls_env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(wlm_proc.returncode, 0, wlm_proc.stdout + wlm_proc.stderr)
        wlm_calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertIn(["HOST_ECHOSCU", "-aet", "TEST_SCU", "-aec", "DCMTK_WLM", "localhost", "11115"], wlm_calls)

    def test_test_rejects_cleartext_suites_on_tls_stack_and_allows_tls_safe_suites(self):
        fake = self.path / "docker"
        fake.write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    fmt = a[1]
    if 'Config.Env' in fmt:
        print('TLS_ENABLED=true')
    else:
        print('healthy' if 'Health' in fmt else 'running')
""")
        fake.chmod(0o755)
        for bad_suite in ("all", "find"):
            with self.subTest(bad_suite=bad_suite):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc = subprocess.run(
                    ["bash", str(self.path / "pacs.sh"), "test", bad_suite],
                    env=self.env, capture_output=True, text=True, timeout=10,
                )
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("./pacs.sh test tls", proc.stderr)
                calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
                self.assertFalse(any(c[:2] in (["compose", "exec"], ["compose", "restart"]) for c in calls))

        for ok_suite, script in (
            ("tls", "/tests/test-tls.sh"),
            ("worklist", "/tests/test-worklist.sh"),
            ("protocol-coverage", "/tests/test-protocol-coverage.sh"),
        ):
            with self.subTest(ok_suite=ok_suite):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                self.assertEqual(
                    self.run_cli(ok_suite),
                    ["compose", "exec", "-T", "test-client", "bash", script],
                )

    def test_echo_routes_restricted_pacs_through_test_client_even_with_host_echoscu(self):
        restricted_env = dict(self.env, PATH=self._minimal_bin(with_echoscu=True))
        fake = Path(restricted_env["PATH"].split(os.pathsep)[0]) / "docker"
        fake.write_text("""#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['DOCKER_CALLS'], 'a') as f:
    f.write(json.dumps(a) + '\\n')
if a[:3] == ['compose', 'ps', '-q']:
    print('container-' + a[3])
elif a and a[0] == 'inspect':
    fmt, cid = ' '.join(a[1:-1]), a[-1]
    if 'Config.Env' in fmt:
        if cid == 'container-pacs-server':
            print('CONFIG_TEMPLATE=/etc/dcmtk/dcmqrscp-primary-restricted.cfg.template')
        else:
            print('ROLE=other')
    elif 'config_files' in fmt:
        print('docker-compose.yml,docker-compose.restricted.yml')
    else:
        print('healthy' if 'Health' in fmt else 'running')
""")
        fake.chmod(0o755)

        for args, host, ae in (
            ([], "pacs-server", "DCMTK_PACS"),
            (["localhost", "11113"], "pacs-server-2", "DCMTK_PAC2"),
        ):
            with self.subTest(args=args):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo", *args],
                                      env=restricted_env, capture_output=True, text=True, timeout=10)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
                self.assertFalse(any(c and c[0] == "HOST_ECHOSCU" for c in calls))
                exec_call = next(c for c in calls if c[:2] == ["compose", "exec"])
                self.assertEqual(exec_call, [
                    "compose", "exec", "-T", "test-client",
                    "echoscu", "-aet", "TEST_SCU", "-aec", ae, host, "11112",
                ])

        (self.path / "calls.jsonl").unlink(missing_ok=True)
        wlm_proc = subprocess.run(
            ["bash", str(self.path / "pacs.sh"), "echo", "localhost", "11115"],
            env=restricted_env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(wlm_proc.returncode, 0, wlm_proc.stdout + wlm_proc.stderr)
        wlm_calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertIn(["HOST_ECHOSCU", "-aet", "TEST_SCU", "-aec", "DCMTK_WLM", "localhost", "11115"], wlm_calls)

    def test_echo_uses_custom_pacs_bind_addr_on_host_and_container(self):
        (self.path / ".env").write_text("PACS_BIND_ADDR=192.168.50.10\nPACS1_HOST_PORT=12112\n")
        host_env = dict(self.env, PATH=self._minimal_bin(with_echoscu=True))
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo"],
                              env=host_env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        calls = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        self.assertIn(["HOST_ECHOSCU", "-aet", "TEST_SCU", "-aec", "DCMTK_PACS", "192.168.50.10", "12112"], calls)

        cont_env = dict(self.env, PATH=self._minimal_bin(with_echoscu=False))
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc2 = subprocess.run(["bash", str(self.path / "pacs.sh"), "echo", "192.168.50.10", "11113"],
                               env=cont_env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc2.returncode, 0, proc2.stdout + proc2.stderr)
        calls2 = [json.loads(line) for line in (self.path / "calls.jsonl").read_text().splitlines()]
        exec_call = next(c for c in calls2 if c[:2] == ["compose", "exec"])
        self.assertEqual(exec_call, [
            "compose", "exec", "-T", "test-client",
            "echoscu", "-aet", "TEST_SCU", "-aec", "DCMTK_PAC2", "pacs-server-2", "11112",
        ])

    def test_help_documents_ghcr_pull_and_build_flags(self):
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), "help"],
                              env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        for token in ("--ghcr", "--pull", "--build"):
            self.assertIn(token, proc.stdout)


if __name__ == "__main__":
    unittest.main()
