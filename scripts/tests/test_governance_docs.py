#!/usr/bin/env python3
"""Governance, documentation parity, and workflow invariant tests.

Runs under standard-library unittest only so `Host tests` needs no third-party
packages while guarding version SSOT alignment, YAML frontmatter registries,
SARIF/attestation workflow hygiene, and attribution rules.
"""

from pathlib import Path
import re
import subprocess
import unittest


REPO_ROOT = Path(__file__).resolve().parents[2]
SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
DOC_ID_RE = re.compile(r"^DCM-[A-Z]{4}-\d{3}$")
BINARY_SUFFIXES = {
    ".dcm",
    ".gz",
    ".ico",
    ".jpg",
    ".jpeg",
    ".pdf",
    ".png",
    ".tar",
    ".tgz",
    ".webp",
    ".zip",
}


def parse_frontmatter(path: Path) -> dict[str, str]:
    """Parse leading YAML frontmatter key/value pairs using stdlib only."""
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    if len(lines) < 3 or lines[0].strip() != "---":
        raise AssertionError(f"{path}: missing opening '---' YAML frontmatter")

    data: dict[str, str] = {}
    end_idx = None
    for idx in range(1, len(lines)):
        line = lines[idx]
        if line.strip() == "---":
            end_idx = idx
            break
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        match = re.match(r'^([A-Za-z0-9_]+):\s*(.*)$', line)
        if not match:
            raise AssertionError(f"{path}:{idx + 1}: invalid frontmatter line: {line!r}")
        key = match.group(1)
        val = match.group(2).strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
            val = val[1:-1]
        data[key] = val

    if end_idx is None:
        raise AssertionError(f"{path}: unterminated YAML frontmatter")
    return data


class GovernanceDocsTests(unittest.TestCase):
    def test_version_ssot_parity(self) -> None:
        version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        match = SEMVER_RE.match(version)
        self.assertIsNotNone(match, f"VERSION must be SemVer X.Y.Z, got {version!r}")
        assert match is not None
        major, minor, _patch = match.groups()
        tag = f"v{version}"

        changelog = (REPO_ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertRegex(
            changelog,
            rf"(?m)^## \[{re.escape(version)}\] - \d{{4}}-\d{{2}}-\d{{2}}$",
            "CHANGELOG.md missing dated heading for VERSION",
        )
        self.assertIn(f"[Unreleased]: https://github.com/kcenon/dcmtk-docker/compare/{tag}...", changelog)
        self.assertRegex(
            changelog,
            rf"(?m)^\[{re.escape(version)}\]: https://github\.com/kcenon/dcmtk-docker/compare/v[^\s]+\.\.\.{re.escape(tag)}$",
        )

        release_link = f"[{tag}](https://github.com/kcenon/dcmtk-docker/releases/tag/{tag})"
        for readme_name in ("README.md", "README.kr.md"):
            content = (REPO_ROOT / readme_name).read_text(encoding="utf-8")
            self.assertIn(release_link, content, f"{readme_name} missing release link {release_link}")

        agents = (REPO_ROOT / "AGENTS.md").read_text(encoding="utf-8")
        self.assertIn(f"version `{version}`", agents)
        self.assertIn(f"`VERSION` (`{version}`)", agents)
        self.assertIn(f"matching `{tag}` release link", agents)

        security = (REPO_ROOT / "SECURITY.md").read_text(encoding="utf-8")
        self.assertIn(f"`{major}.{minor}.x`", security)
        self.assertIn(f"`< {major}.{minor}.0`", security)

        for arch_rel, label in (
            ("docs/ARCHITECTURE.md", f"**Version:** {version}"),
            ("docs/ARCHITECTURE.kr.md", f"**버전:** {version}"),
        ):
            arch_path = REPO_ROOT / arch_rel
            arch_text = arch_path.read_text(encoding="utf-8")
            fm = parse_frontmatter(arch_path)
            self.assertEqual(fm.get("doc_version"), version, f"{arch_rel} frontmatter doc_version mismatch")
            self.assertIn(f"(`{tag}`)", arch_text, f"{arch_rel} missing ({tag}) marker")
            self.assertIn(label, arch_text, f"{arch_rel} missing {label}")

        dev_doc = (REPO_ROOT / "docs/12_development.md").read_text(encoding="utf-8")
        self.assertIn(f"Active {tag} architecture (English)", dev_doc)
        self.assertIn(f"Active {tag} architecture (Korean)", dev_doc)

        bug_tpl = (REPO_ROOT / ".github/ISSUE_TEMPLATE/bug_report.yml").read_text(encoding="utf-8")
        self.assertIn(f"Release/Tag: {tag}", bug_tpl)

        svg_expectations = {
            "docs/assets/diagrams/docker-network-topology.svg": f">{tag}<",
            "docs/assets/diagrams/docker-network-topology-dark.svg": f">{tag}<",
            "docs/assets/diagrams/ecosystem-self.svg": f">{tag} | MIT<",
            "docs/assets/diagrams/ecosystem-self-dark.svg": f">{tag} | MIT<",
        }
        for svg_rel, expected in svg_expectations.items():
            svg_text = (REPO_ROOT / svg_rel).read_text(encoding="utf-8")
            self.assertIn(expected, svg_text, f"{svg_rel} missing {expected}")

    def test_docs_registry_and_frontmatter(self) -> None:
        index_path = REPO_ROOT / "docs/README.md"
        index_text = index_path.read_text(encoding="utf-8")
        index_fm = parse_frontmatter(index_path)

        required_keys = (
            "doc_id",
            "doc_title",
            "doc_version",
            "doc_date",
            "doc_status",
            "project",
            "category",
        )
        seen_ids: dict[str, str] = {}

        def validate_fm(rel: str, fm: dict[str, str]) -> None:
            for key in required_keys:
                self.assertTrue(fm.get(key), f"{rel}: missing or empty frontmatter key {key!r}")
            self.assertEqual(fm["project"], "dcmtk-docker", f"{rel}: unexpected project")
            self.assertRegex(fm["doc_date"], DATE_RE, f"{rel}: invalid doc_date {fm['doc_date']!r}")
            self.assertRegex(fm["doc_id"], DOC_ID_RE, f"{rel}: invalid doc_id {fm['doc_id']!r}")
            prev = seen_ids.get(fm["doc_id"])
            self.assertIsNone(prev, f"duplicate doc_id {fm['doc_id']} in {rel} and {prev}")
            seen_ids[fm["doc_id"]] = rel

        validate_fm("docs/README.md", index_fm)

        section_match = re.search(
            r"(?ms)^## Document Index\n(.*?)(?:^## |\Z)",
            index_text,
        )
        self.assertIsNotNone(section_match, "docs/README.md missing '## Document Index' section")
        assert section_match is not None

        rows = re.findall(
            r"^\|\s*\d+\s*\|\s*(DCM-[A-Z]{4}-\d{3})\s*\|[^|]+\|\s*\[[^\]]+\]\(\./([^)]+)\)\s*\|",
            section_match.group(1),
            flags=re.MULTILINE,
        )
        self.assertEqual(len(rows), 12, f"Expected 12 registered docs, found {len(rows)}")
        self.assertIn(f"Total documents: **{len(rows)}**", index_text)

        for expected_id, rel_doc in rows:
            doc_path = REPO_ROOT / "docs" / rel_doc
            self.assertTrue(doc_path.is_file(), f"Registered document missing: docs/{rel_doc}")
            fm = parse_frontmatter(doc_path)
            validate_fm(f"docs/{rel_doc}", fm)
            self.assertEqual(
                fm["doc_id"],
                expected_id,
                f"docs/{rel_doc} doc_id {fm['doc_id']} != registry {expected_id}",
            )

    def test_workflow_sarif_and_attestation_invariants(self) -> None:
        workflows = sorted((REPO_ROOT / ".github/workflows").glob("*.yml"))
        self.assertTrue(workflows, "Expected workflow YAML files under .github/workflows/")

        sarif_steps_checked = 0
        for wf in workflows:
            text = wf.read_text(encoding="utf-8")
            self.assertNotIn(
                "actions/attest-sbom",
                text,
                f"{wf.name}: uses deprecated actions/attest-sbom; migrate to actions/attest",
            )
            lines = text.splitlines()
            for idx, line in enumerate(lines):
                if "aquasecurity/trivy-action@" in line:
                    block = [line]
                    base_indent = len(line) - len(line.lstrip())
                    for follow in lines[idx + 1 :]:
                        if follow.strip() and not follow.lstrip().startswith("#"):
                            cur_indent = len(follow) - len(follow.lstrip())
                            if cur_indent <= base_indent and follow.lstrip().startswith("- "):
                                break
                            if cur_indent < base_indent:
                                break
                        block.append(follow)
                    block_text = "\n".join(block)
                    if re.search(r"format:\s*['\"]?sarif['\"]?", block_text):
                        sarif_steps_checked += 1
                        self.assertRegex(
                            block_text,
                            r"limit-severities-for-sarif:\s*true",
                            f"{wf.name}:{idx + 1}: Trivy SARIF step missing limit-severities-for-sarif: true",
                        )

        self.assertGreaterEqual(
            sarif_steps_checked,
            2,
            "Expected at least 2 Trivy SARIF upload steps across workflows",
        )

    def test_no_ai_attribution_in_tracked_files(self) -> None:
        proc = subprocess.run(
            ["git", "ls-files"],
            cwd=REPO_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        vendor_a = "Cla" + "ude"
        vendor_b = "Anthr" + "opic"
        coauthor_re = re.compile(
            rf"(?im)^\s*Co-Authored-By:.*({vendor_a}|{vendor_b}|noreply@{vendor_b.lower()}\.com)"
        )
        prose_re = re.compile(
            rf"(?i)\b(generated|created|authored)\s+(with|by|using)\s+({vendor_a}|{vendor_b})\b"
        )
        email_re = re.compile(rf"(?i)noreply@{vendor_b.lower()}\.com")

        violations: list[str] = []
        for rel in proc.stdout.splitlines():
            path = REPO_ROOT / rel
            if not path.is_file() or path.suffix.lower() in BINARY_SUFFIXES:
                continue
            text = path.read_text(encoding="utf-8", errors="ignore")
            if coauthor_re.search(text) or prose_re.search(text) or email_re.search(text):
                violations.append(rel)

        self.assertEqual(violations, [], f"Forbidden attribution detected in: {violations}")


if __name__ == "__main__":
    unittest.main()
