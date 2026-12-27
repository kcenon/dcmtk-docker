"""Unit tests for scripts/pacs-storage-recovery.sh without Docker or DCMTK."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "pacs-storage-recovery.sh"


class EntrypointRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bindir = self.root / "bin"
        self.bindir.mkdir()
        self.ae_dir = self.root / "db" / "DCMTK_PACS"
        self.ae_dir.mkdir(parents=True)
        self.calls_log = self.root / "tool_calls.log"
        self.corrupt_fail_set = self.root / "bad_dcmdump.txt"
        self.idx_mock_out = self.root / "dcmqridx_p_out.txt"
        self.idx_mock_rc = self.root / "dcmqridx_p_rc.txt"
        self.idx_fail = self.root / "dcmqridx_fail.flag"

        for tool in ("awk", "bash", "basename", "cat", "cmp", "date", "find",
                     "grep", "mkdir", "mktemp", "mv", "perl", "rm", "sed",
                     "sort", "tr", "wc"):
            src = shutil.which(tool)
            if src and not (self.bindir / tool).exists():
                (self.bindir / tool).symlink_to(src)

        dcmdump = self.bindir / "dcmdump"
        dcmdump.write_text(
            f"#!{sys.executable}\n"
            "import os, sys\n"
            "from pathlib import Path\n"
            "target = sys.argv[-1]\n"
            "bad_file = Path(os.environ['BAD_DCMDUMP_FILE'])\n"
            "bad = set(bad_file.read_text().splitlines()) if bad_file.exists() else set()\n"
            "if target in bad:\n"
            "    sys.exit(1)\n"
            "sys.exit(0)\n"
        )
        dcmdump.chmod(0o755)

        dcmqridx = self.bindir / "dcmqridx"
        dcmqridx.write_text(
            f"#!{sys.executable}\n"
            "import os, sys\n"
            "from pathlib import Path\n"
            "args = sys.argv[1:]\n"
            "with open(os.environ['TOOL_CALLS'], 'a') as f:\n"
            "    f.write('dcmqridx ' + ' '.join(args) + '\\n')\n"
            "if args and args[0] == '-p':\n"
            "    out = Path(os.environ['IDX_P_OUT'])\n"
            "    if out.exists():\n"
            "        sys.stdout.write(out.read_text())\n"
            "    rc_file = Path(os.environ['IDX_P_RC'])\n"
            "    rc = int(rc_file.read_text().strip()) if rc_file.exists() else 0\n"
            "    sys.exit(rc)\n"
            "if Path(os.environ['IDX_FAIL']).exists():\n"
            "    sys.stderr.write('E: simulated dcmqridx failure\\n')\n"
            "    sys.exit(1)\n"
            "ae_dir = Path(args[0])\n"
            "(ae_dir / 'index.dat').write_bytes(b'DCMQRDB_INDEX')\n"
            "sys.exit(0)\n"
        )
        dcmqridx.chmod(0o755)

        self.env = {
            "PATH": str(self.bindir),
            "TOOL_CALLS": str(self.calls_log),
            "BAD_DCMDUMP_FILE": str(self.corrupt_fail_set),
            "IDX_P_OUT": str(self.idx_mock_out),
            "IDX_P_RC": str(self.idx_mock_rc),
            "IDX_FAIL": str(self.idx_fail),
        }

    def run_fn(self, body):
        cmd = (
            f"set -euo pipefail\n"
            f"source '{SCRIPT}'\n"
            f"{body}\n"
        )
        return subprocess.run(
            ["bash", "-c", cmd],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=20,
        )

    @staticmethod
    def write_valid_part10(path: Path, extra=b"\x02\x00\x00\x00UL\x04\x00\x00\x00\x00\x00"):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes((b"\x00" * 128) + b"DICM" + extra)

    def test_sweep_removes_orphans_and_quarantines_bad_headers_in_single_pass(self):
        for i in range(200):
            self.write_valid_part10(self.ae_dir / f"CT_ok_{i:03d}.dcm")
        (self.ae_dir / "CT_zero_1.dcm").write_bytes(b"")
        (self.ae_dir / "CT_zero_2.dcm").write_bytes(b"")
        (self.ae_dir / "CT_bad_1.dcm").write_bytes(b"NOT_DICOM_HEADER_DATA")
        (self.ae_dir / "CT_short_2.dcm").write_bytes(b"\x00" * 64)

        proc = self.run_fn(
            f"sweep_pacs_storage '{self.ae_dir}'\n"
            "echo \"ORPHANS=${PACS_ORPHANS_REMOVED} QUARANTINED=${PACS_QUARANTINED_COUNT}\"\n"
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("ORPHANS=2 QUARANTINED=2", proc.stdout)
        self.assertFalse((self.ae_dir / "CT_zero_1.dcm").exists())
        self.assertFalse((self.ae_dir / "CT_zero_2.dcm").exists())
        self.assertFalse((self.ae_dir / "CT_bad_1.dcm").exists())
        self.assertFalse((self.ae_dir / "CT_short_2.dcm").exists())
        self.assertEqual((self.ae_dir / ".corrupt" / "CT_bad_1.dcm.corrupt").read_bytes(),
                         b"NOT_DICOM_HEADER_DATA")
        self.assertTrue((self.ae_dir / ".corrupt" / "CT_short_2.dcm.corrupt").is_file())
        self.assertEqual(len(list(self.ae_dir.glob("CT_ok_*.dcm"))), 200)

    def test_quarantine_collision_preserves_prior_corrupt_file(self):
        bad1 = self.ae_dir / "CT_dup.dcm"
        bad1.write_bytes(b"FIRST_CORRUPT\n")
        proc1 = self.run_fn(f"quarantine_corrupt_dcm '{self.ae_dir}' '{bad1}' 'first'")
        self.assertEqual(proc1.returncode, 0, proc1.stderr)

        bad2 = self.ae_dir / "CT_dup.dcm"
        bad2.write_bytes(b"SECOND_CORRUPT\n")
        proc2 = self.run_fn(f"quarantine_corrupt_dcm '{self.ae_dir}' '{bad2}' 'second'")
        self.assertEqual(proc2.returncode, 0, proc2.stderr)

        corrupt_dir = self.ae_dir / ".corrupt"
        self.assertEqual((corrupt_dir / "CT_dup.dcm.corrupt").read_bytes(), b"FIRST_CORRUPT\n")
        siblings = sorted(p for p in corrupt_dir.glob("CT_dup.dcm.*.corrupt"))
        self.assertEqual(len(siblings), 1)
        self.assertEqual(siblings[0].read_bytes(), b"SECOND_CORRUPT\n")

    def test_reconcile_skips_rebuild_when_index_matches_disk(self):
        f1 = self.ae_dir / "seed" / "ct_1.dcm"
        f2 = self.ae_dir / "CT_ext_1.dcm"
        self.write_valid_part10(f1)
        self.write_valid_part10(f2)
        (self.ae_dir / "index.dat").write_bytes(b"VALID_INDEX")
        self.idx_mock_out.write_text(
            f"  Filename: {f2}\n"
            f"  Filename: {f1}\n"
            "RECORDS IN THIS INDEXFILE: 2\n"
        )

        proc = self.run_fn(f"PACS_QUARANTINED_COUNT=0 reconcile_pacs_index '{self.ae_dir}'")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("Index verified (2 records", proc.stdout)
        calls = self.calls_log.read_text().splitlines()
        self.assertEqual(calls, [f"dcmqridx -p {self.ae_dir}"])

    def test_reconcile_rebuilds_on_corrupt_truncated_zero_or_drifted_index(self):
        f1 = self.ae_dir / "seed" / "ct_1.dcm"
        f2 = self.ae_dir / "CT_ext_1.dcm"
        bad_body = self.ae_dir / "CT_trunc_body.dcm"
        self.write_valid_part10(f1)
        self.write_valid_part10(f2)

        cases = [
            ("corrupt_header", b"CORRUPT_HEADER", "E: invalid/unsupported QRDB database version\n", 0, False),
            ("zero_byte", b"", "", 0, False),
            ("truncated_missing_record", b"PARTIAL", f"  Filename: {f1}\nRECORDS IN THIS INDEXFILE: 1\n", 0, False),
            ("stale_extra_record", b"STALE", f"  Filename: {f1}\n  Filename: {f2}\n  Filename: {self.ae_dir / 'deleted.dcm'}\nRECORDS IN THIS INDEXFILE: 3\n", 0, False),
            ("truncated_body_quarantined", b"CORRUPT", "E: bad index\n", 1, True),
        ]
        for label, idx_bytes, p_out, p_rc, with_bad_body in cases:
            with self.subTest(case=label):
                self.calls_log.unlink(missing_ok=True)
                self.corrupt_fail_set.unlink(missing_ok=True)
                bad_body.unlink(missing_ok=True)
                for stale in (self.ae_dir / ".corrupt").glob("*") if (self.ae_dir / ".corrupt").exists() else []:
                    stale.unlink()
                (self.ae_dir / "index.dat").write_bytes(idx_bytes)
                self.idx_mock_out.write_text(p_out)
                self.idx_mock_rc.write_text(str(p_rc))
                if with_bad_body:
                    self.write_valid_part10(bad_body)
                    self.corrupt_fail_set.write_text(f"{bad_body}\n")

                proc = self.run_fn(
                    f"sweep_pacs_storage '{self.ae_dir}'\n"
                    f"reconcile_pacs_index '{self.ae_dir}'\n"
                )
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertIn("Rebuilding PACS index.dat", proc.stderr)
                calls = self.calls_log.read_text().splitlines()
                rebuild_calls = [c for c in calls if not c.startswith("dcmqridx -p ")]
                self.assertEqual(len(rebuild_calls), 1, calls)
                self.assertIn(str(f1), rebuild_calls[0])
                self.assertIn(str(f2), rebuild_calls[0])
                if with_bad_body:
                    self.assertFalse(bad_body.exists())
                    self.assertTrue((self.ae_dir / ".corrupt" / "CT_trunc_body.dcm.corrupt").is_file())
                    self.assertNotIn(str(bad_body), rebuild_calls[0])

    def test_reconcile_noop_on_clean_empty_archive(self):
        proc = self.run_fn(f"PACS_QUARANTINED_COUNT=0 reconcile_pacs_index '{self.ae_dir}'")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertFalse(self.calls_log.exists())

    def test_sweep_recursively_handles_seed_orphans_and_bad_headers(self):
        good_seed = self.ae_dir / "seed" / "ct" / "ct_pat001_1.dcm"
        orphan_seed = self.ae_dir / "seed" / "ct" / "ct_pat001_2.dcm"
        bad_seed = self.ae_dir / "seed" / "mr" / "mr_pat002_s1_1.dcm"
        self.write_valid_part10(good_seed)
        orphan_seed.parent.mkdir(parents=True, exist_ok=True)
        orphan_seed.write_bytes(b"")
        bad_seed.parent.mkdir(parents=True, exist_ok=True)
        bad_seed.write_bytes(b"BAD_SEED_HEADER")
        (self.ae_dir / "seed" / "loop_link").symlink_to(self.ae_dir / "seed")

        proc = self.run_fn(
            f"sweep_pacs_storage '{self.ae_dir}'\n"
            "echo \"ORPHANS=${PACS_ORPHANS_REMOVED} QUARANTINED=${PACS_QUARANTINED_COUNT} SEED_DAMAGED=${PACS_SEED_DAMAGED}\"\n"
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("ORPHANS=1 QUARANTINED=1 SEED_DAMAGED=1", proc.stdout)
        self.assertTrue(good_seed.is_file())
        self.assertFalse(orphan_seed.exists())
        self.assertFalse(bad_seed.exists())
        self.assertEqual(
            (self.ae_dir / ".corrupt" / "mr_pat002_s1_1.dcm.corrupt").read_bytes(),
            b"BAD_SEED_HEADER",
        )

    def test_rebuild_recursively_quarantines_seed_and_self_heals_when_enabled(self):
        ext_dcm = self.ae_dir / "CT_ext_keep.dcm"
        bad_seed = self.ae_dir / "seed" / "ct" / "ct_pat001_1.dcm"
        self.write_valid_part10(ext_dcm)
        self.write_valid_part10(bad_seed)
        self.corrupt_fail_set.write_text(f"{bad_seed}\n")

        fake_gen = self.root / "fake_generate_test_data.sh"
        fake_gen.write_text(
            "#!/usr/bin/env bash\n"
            "set -euo pipefail\n"
            "mkdir -p \"$1/ct\"\n"
            "perl -e 'print \"\\0\" x 128, \"DICM\", \"HEALED\"' > \"$1/ct/ct_pat001_1.dcm\"\n"
        )
        fake_gen.chmod(0o755)

        proc = self.run_fn(
            f"GENERATE_TEST_DATA=true PACS_SEED_GENERATOR='{fake_gen}' "
            f"rebuild_pacs_index '{self.ae_dir}' 'unit-test-seed-body-corrupt'\n"
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertTrue((self.ae_dir / ".corrupt" / "ct_pat001_1.dcm.corrupt").is_file())
        self.assertTrue(bad_seed.is_file())
        self.assertIn(b"HEALED", bad_seed.read_bytes())
        calls = self.calls_log.read_text().splitlines()
        self.assertEqual(len(calls), 1, calls)
        self.assertIn(str(ext_dcm), calls[0])
        self.assertIn(str(bad_seed), calls[0])
        self.assertLess(calls[0].index(str(bad_seed)), calls[0].index(str(ext_dcm)))


if __name__ == "__main__":
    unittest.main()
