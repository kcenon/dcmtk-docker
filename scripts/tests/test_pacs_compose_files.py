"""Commands that recreate services keep the compose files of the stack (#136).

pacs.sh passes no -f to docker compose. A fake docker records each call with
the COMPOSE_FILE and COMPOSE_PATH_SEPARATOR it received, so no daemon is needed.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
ADD_PEER = ("add-peer", "extra", "EXTRA_AE", "10.0.0.9", "104")

# FAKE_STACK maps container IDs to {"files": label, "running": bool}.
# "compose down" empties the stack, as a real down does before reset's up.
FAKE_DOCKER = r"""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
a = sys.argv[1:]
state = Path(os.environ["FAKE_STATE"])
with open(os.environ["DOCKER_CALLS"], "a") as f:
    f.write(json.dumps({"args": a,
                        "COMPOSE_FILE": os.environ.get("COMPOSE_FILE"),
                        "COMPOSE_PATH_SEPARATOR": os.environ.get("COMPOSE_PATH_SEPARATOR")}) + "\n")
stack = {} if (state / "down").exists() else json.loads(os.environ.get("FAKE_STACK", "{}"))
if a[:2] == ["compose", "down"]:
    (state / "down").touch()
elif a[:2] == ["compose", "ps"]:
    rest = a[2:]
    if rest == ["-a", "-q"]:
        print("\n".join(stack))
    elif rest == ["-q"]:
        print("\n".join(c for c, v in stack.items() if v["running"]))
    elif rest[:1] == ["-q"]:
        print("container-" + rest[1])
elif a and a[0] == "inspect":
    fmt = " ".join(a[1:-1])
    if "config_files" in fmt:
        print(stack[a[-1]]["files"])
    else:
        print("healthy" if "Health" in fmt else "running")
"""


class StackComposeFilesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        shutil.copy(ROOT / "pacs.sh", self.path)
        fake = self.path / "docker"
        fake.write_text(FAKE_DOCKER)
        fake.chmod(0o755)
        state = self.path / "state"
        state.mkdir()
        # A space in the directory catches word splitting of the file list.
        stack_dir = self.path / "stack dir"
        stack_dir.mkdir()
        self.base = stack_dir / "docker-compose.yml"
        tls = stack_dir / "docker-compose.tls.yml"
        self.ghcr = stack_dir / "docker-compose.ghcr.yml"
        for path in (self.base, tls, self.ghcr):
            path.write_text("services: {}\n")
        self.overlay = "{},{}".format(self.base, tls)
        self.ghcr_overlay = "{},{}".format(self.base, self.ghcr)
        self.env_file = self.path / ".env"
        self.env_file.write_text("EXTRA_PEERS=\n")
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ("COMPOSE_FILE", "COMPOSE_PATH_SEPARATOR", "EXTRA_PEERS", "PACS_USE_GHCR")}
        self.env.update(PATH=str(self.path) + os.pathsep + os.environ["PATH"],
                        DOCKER_CALLS=str(self.path / "calls.jsonl"),
                        FAKE_STATE=str(state))

    def stack(self, *containers):
        self.env["FAKE_STACK"] = json.dumps(
            {"c%d" % i: {"files": files, "running": running}
             for i, (files, running) in enumerate(containers)})

    def run_cli(self, *args):
        proc = subprocess.run(["bash", str(self.path / "pacs.sh"), *args], env=self.env,
                              capture_output=True, text=True, timeout=20)
        log = self.path / "calls.jsonl"
        calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        return proc, calls

    @staticmethod
    def compose(calls, command):
        return [c for c in calls if c["args"][:2] == ["compose", command]]

    def assert_stack_files(self, call):
        self.assertEqual((call["COMPOSE_FILE"], call["COMPOSE_PATH_SEPARATOR"]),
                         (self.overlay, ","), call["args"])

    def test_add_peer_recreates_the_pacs_from_the_stack_files(self):
        self.stack((self.overlay, True), (self.overlay, True))
        proc, calls = self.run_cli(*ADD_PEER)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        (up,) = self.compose(calls, "up")
        self.assertEqual(up["args"], ["compose", "up", "-d", "pacs-server", "pacs-server-2"])
        self.assert_stack_files(up)
        self.assertIn("EXTRA_PEERS=extra=EXTRA_AE:10.0.0.9:104\n", self.env_file.read_text())

    def test_up_uses_the_stack_files(self):
        self.stack((self.overlay, True))
        proc, calls = self.run_cli("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        (up,) = self.compose(calls, "up")
        self.assertEqual(up["args"], ["compose", "up", "-d", "--build"])
        self.assert_stack_files(up)
        waited = [c["args"][3] for c in calls if c["args"][:3] == ["compose", "ps", "-q"]]
        self.assertIn("test-client", waited)

    def test_up_returns_nonzero_when_a_service_stays_unhealthy(self):
        fake = self.path / "docker"
        target = 'print("healthy" if "Health" in fmt else "running")'
        self.assertIn(target, FAKE_DOCKER)
        fake.write_text(FAKE_DOCKER.replace(
            target,
            'print("starting" if ("Health" in fmt and "test-client" in a[-1]) else ("healthy" if "Health" in fmt else "running"))',
        ))
        fake.chmod(0o755)
        self.stack((self.overlay, True))
        self.env["PACS_UP_TIMEOUT"] = "1"
        proc, _ = self.run_cli("up")
        self.assertNotEqual(proc.returncode, 0)

    def test_down_and_clean_keep_stack_files_and_tolerate_bad_labels(self):
        for cmd in ("down", "clean"):
            with self.subTest(cmd=cmd, mode="valid"):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                (self.path / "state" / "down").unlink(missing_ok=True)
                self.stack((self.overlay, True), (self.overlay, True))
                proc, calls = self.run_cli(cmd)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                (dc,) = self.compose(calls, "down")
                self.assert_stack_files(dc)
            for label_mode, containers in (
                ("mismatch", ((self.overlay, True), (str(self.base), True))),
                ("missing-file", (("{},{}".format(self.base, self.path / "gone.yml"), True),)),
                ("empty-label", (("", True),)),
            ):
                with self.subTest(cmd=cmd, mode=label_mode):
                    (self.path / "calls.jsonl").unlink(missing_ok=True)
                    (self.path / "state" / "down").unlink(missing_ok=True)
                    self.stack(*containers)
                    proc, calls = self.run_cli(cmd)
                    self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                    (dc,) = self.compose(calls, "down")
                    self.assertEqual(dc["COMPOSE_FILE"], None)

    def test_reset_removes_and_restarts_with_the_stack_files(self):
        self.stack((self.overlay, True))
        proc, calls = self.run_cli("reset")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        (down,) = self.compose(calls, "down")
        (up,) = self.compose(calls, "up")
        self.assertEqual(down["args"], ["compose", "down", "-v"])
        self.assertLess(calls.index(down), calls.index(up))
        self.assert_stack_files(down)
        self.assert_stack_files(up)

    def test_stopped_stack_counts_too(self):
        self.stack((self.overlay, False))
        proc, calls = self.run_cli("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assert_stack_files(self.compose(calls, "up")[0])

    def test_without_containers_compose_resolves_files_itself(self):
        for user_value in ("docker-compose.yml:docker-compose.tls.yml", None):
            with self.subTest(COMPOSE_FILE=user_value):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                self.env.pop("COMPOSE_FILE", None)
                if user_value is not None:
                    self.env["COMPOSE_FILE"] = user_value
                self.stack()
                proc, calls = self.run_cli("up")
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                (up,) = self.compose(calls, "up")
                self.assertEqual((up["COMPOSE_FILE"], up["COMPOSE_PATH_SEPARATOR"]),
                                 (user_value, None))

    def test_stack_files_take_precedence_over_compose_file(self):
        self.env["COMPOSE_FILE"] = str(self.base)
        self.stack((self.overlay, True))
        proc, calls = self.run_cli("up")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assert_stack_files(self.compose(calls, "up")[0])

    def assert_add_peer_refused(self):
        before = self.env_file.read_bytes()
        proc, calls = self.run_cli(*ADD_PEER)
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(self.compose(calls, "up"), [])
        self.assertEqual(self.env_file.read_bytes(), before)
        self.assertIn("./pacs.sh down", proc.stderr)

    def test_refuses_containers_started_with_different_files(self):
        self.stack((self.overlay, True), (str(self.base), True))
        self.assert_add_peer_refused()

    def test_refuses_a_missing_compose_file(self):
        self.stack(("{},{}".format(self.base, self.path / "gone.yml"), True))
        self.assert_add_peer_refused()

    def test_refuses_a_container_without_the_label(self):
        self.stack(("", True))
        self.assert_add_peer_refused()

    def test_up_ghcr_pull_and_env_modes_without_existing_containers(self):
        self.stack()
        proc, calls = self.run_cli("up", "--ghcr")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        (up,) = self.compose(calls, "up")
        self.assertEqual(up["args"], ["compose", "up", "-d", "--no-build"])
        self.assertEqual((up["COMPOSE_FILE"], up["COMPOSE_PATH_SEPARATOR"]),
                         ("docker-compose.yml,docker-compose.ghcr.yml", ","))

        for pull_args in (("up", "--pull"), ("up", "--ghcr", "--pull")):
            with self.subTest(args=pull_args):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc_pull, calls_pull = self.run_cli(*pull_args)
                self.assertEqual(proc_pull.returncode, 0, proc_pull.stdout + proc_pull.stderr)
                (up_pull,) = self.compose(calls_pull, "up")
                self.assertEqual(up_pull["args"], ["compose", "up", "-d", "--no-build", "--pull", "always"])
                self.assertEqual((up_pull["COMPOSE_FILE"], up_pull["COMPOSE_PATH_SEPARATOR"]),
                                 ("docker-compose.yml,docker-compose.ghcr.yml", ","))

        # PACS_USE_GHCR=true via env and via .env both select GHCR + --no-build.
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        self.env["PACS_USE_GHCR"] = "true"
        proc_env, calls_env = self.run_cli("up")
        self.assertEqual(proc_env.returncode, 0, proc_env.stdout + proc_env.stderr)
        (up_env,) = self.compose(calls_env, "up")
        self.assertEqual(up_env["args"], ["compose", "up", "-d", "--no-build"])
        self.assertEqual((up_env["COMPOSE_FILE"], up_env["COMPOSE_PATH_SEPARATOR"]),
                         ("docker-compose.yml,docker-compose.ghcr.yml", ","))

        # Explicit --build overrides PACS_USE_GHCR=true on a fresh stack.
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc_build, calls_build = self.run_cli("up", "--build")
        self.assertEqual(proc_build.returncode, 0, proc_build.stdout + proc_build.stderr)
        (up_build,) = self.compose(calls_build, "up")
        self.assertEqual(up_build["args"], ["compose", "up", "-d", "--build"])
        self.assertEqual((up_build["COMPOSE_FILE"], up_build["COMPOSE_PATH_SEPARATOR"]), (None, None))
        self.env.pop("PACS_USE_GHCR", None)

        # PACS_USE_GHCR=true inside .env works identically when env var is unset.
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        self.env_file.write_text("EXTRA_PEERS=\nPACS_USE_GHCR=true\n")
        proc_dotenv, calls_dotenv = self.run_cli("up")
        self.assertEqual(proc_dotenv.returncode, 0, proc_dotenv.stdout + proc_dotenv.stderr)
        (up_dotenv,) = self.compose(calls_dotenv, "up")
        self.assertEqual(up_dotenv["args"], ["compose", "up", "-d", "--no-build"])
        self.assertEqual((up_dotenv["COMPOSE_FILE"], up_dotenv["COMPOSE_PATH_SEPARATOR"]),
                         ("docker-compose.yml,docker-compose.ghcr.yml", ","))

    def test_up_rejects_conflicting_unknown_invalid_and_mismatched_stack_flags(self):
        self.stack()
        for bad_args in (
            ("up", "--ghcr", "--build"),
            ("up", "--pull", "--build"),
            ("up", "--unknown"),
        ):
            with self.subTest(bad_args=bad_args):
                (self.path / "calls.jsonl").unlink(missing_ok=True)
                proc, calls = self.run_cli(*bad_args)
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(self.compose(calls, "up"), [])

        (self.path / "calls.jsonl").unlink(missing_ok=True)
        self.env["PACS_USE_GHCR"] = "invalid"
        proc_bad_env, calls_bad_env = self.run_cli("up")
        self.assertNotEqual(proc_bad_env.returncode, 0)
        self.assertEqual(self.compose(calls_bad_env, "up"), [])
        self.env.pop("PACS_USE_GHCR", None)

        # Running non-GHCR stack refuses --ghcr; running GHCR stack refuses --build.
        self.stack((self.overlay, True))
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc_m1, calls_m1 = self.run_cli("up", "--ghcr")
        self.assertNotEqual(proc_m1.returncode, 0)
        self.assertEqual(self.compose(calls_m1, "up"), [])

        self.stack((self.ghcr_overlay, True))
        (self.path / "calls.jsonl").unlink(missing_ok=True)
        proc_m2, calls_m2 = self.run_cli("up", "--build")
        self.assertNotEqual(proc_m2.returncode, 0)
        self.assertEqual(self.compose(calls_m2, "up"), [])

    def test_ghcr_stack_preserves_no_build_across_up_reset_and_add_peer(self):
        self.stack((self.ghcr_overlay, True), (self.ghcr_overlay, True))

        proc_up, calls_up = self.run_cli("up")
        self.assertEqual(proc_up.returncode, 0, proc_up.stdout + proc_up.stderr)
        (up,) = self.compose(calls_up, "up")
        self.assertEqual(up["args"], ["compose", "up", "-d", "--no-build"])
        self.assertEqual((up["COMPOSE_FILE"], up["COMPOSE_PATH_SEPARATOR"]), (self.ghcr_overlay, ","))

        (self.path / "calls.jsonl").unlink(missing_ok=True)
        (self.path / "state" / "down").unlink(missing_ok=True)
        proc_reset, calls_reset = self.run_cli("reset")
        self.assertEqual(proc_reset.returncode, 0, proc_reset.stdout + proc_reset.stderr)
        (down_r,) = self.compose(calls_reset, "down")
        (up_r,) = self.compose(calls_reset, "up")
        self.assertEqual(down_r["args"], ["compose", "down", "-v"])
        self.assertEqual(up_r["args"], ["compose", "up", "-d", "--no-build"])
        self.assertEqual((up_r["COMPOSE_FILE"], up_r["COMPOSE_PATH_SEPARATOR"]), (self.ghcr_overlay, ","))

        (self.path / "calls.jsonl").unlink(missing_ok=True)
        (self.path / "state" / "down").unlink(missing_ok=True)
        proc_peer, calls_peer = self.run_cli(*ADD_PEER)
        self.assertEqual(proc_peer.returncode, 0, proc_peer.stdout + proc_peer.stderr)
        (up_p,) = self.compose(calls_peer, "up")
        self.assertEqual(up_p["args"], ["compose", "up", "-d", "--no-build", "pacs-server", "pacs-server-2"])
        self.assertEqual((up_p["COMPOSE_FILE"], up_p["COMPOSE_PATH_SEPARATOR"]), (self.ghcr_overlay, ","))


if __name__ == "__main__":
    unittest.main()
