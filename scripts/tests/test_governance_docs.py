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

        for usage_rel in (
            "docs/05_usage_guide.md",
            "docs/05_usage_guide.kr.md",
            "docs/13_pacs_integration_testing.md",
            "docs/13_pacs_integration_testing.kr.md",
        ):
            usage_text = (REPO_ROOT / usage_rel).read_text(encoding="utf-8")
            self.assertIn(
                f"ref: {tag}",
                usage_text,
                f"{usage_rel} missing CI example pin ref: {tag}",
            )

        expected_tag_expr = f":${{PACS_IMAGE_TAG:-{tag}}}"
        for compose_rel in ("docker-compose.ghcr.yml", "docker-compose.standalone.yml"):
            compose_text = (REPO_ROOT / compose_rel).read_text(encoding="utf-8")
            self.assertEqual(
                compose_text.count(expected_tag_expr),
                5,
                f"{compose_rel} must reference {expected_tag_expr} on all 5 services",
            )
            found_tags = set(re.findall(r"PACS_IMAGE_TAG:-(v[0-9]+\.[0-9]+\.[0-9]+)", compose_text))
            self.assertEqual(
                found_tags,
                {tag},
                f"{compose_rel} contains drifted PACS_IMAGE_TAG defaults: {found_tags}",
            )

        env_default = (REPO_ROOT / "env.default").read_text(encoding="utf-8")
        self.assertRegex(
            env_default,
            rf"(?m)^PACS_IMAGE_TAG={re.escape(tag)}$",
            f"env.default missing PACS_IMAGE_TAG={tag}",
        )

    def test_standalone_and_ghcr_compose_invariants(self) -> None:
        expected_services = {
            "pacs-server",
            "pacs-server-2",
            "storescp-receiver",
            "mwl-server",
            "test-client",
        }

        def parse_compose_services(path: Path) -> dict[str, list[str]]:
            services: dict[str, list[str]] = {}
            in_services = False
            current: str | None = None
            for line in path.read_text(encoding="utf-8").splitlines():
                if re.match(r"^services:\s*$", line):
                    in_services = True
                    continue
                if in_services and line and not line[0].isspace() and not line.startswith("#"):
                    in_services = False
                    current = None
                    continue
                if not in_services:
                    continue
                svc_match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
                if svc_match:
                    current = svc_match.group(1)
                    services[current] = []
                elif current is not None:
                    services[current].append(line)
            return services

        ghcr_services = parse_compose_services(REPO_ROOT / "docker-compose.ghcr.yml")
        self.assertEqual(set(ghcr_services), expected_services)

        standalone_path = REPO_ROOT / "docker-compose.standalone.yml"
        standalone_text = standalone_path.read_text(encoding="utf-8")
        standalone_services = parse_compose_services(standalone_path)
        self.assertEqual(set(standalone_services), expected_services)

        self.assertNotRegex(standalone_text, r"(?m)^\s*build:")
        for forbidden_mount in ("./config", "./data", "./tests"):
            self.assertNotIn(forbidden_mount, standalone_text)
        self.assertNotRegex(standalone_text, r"(?m)^\s*-\s+\.{1,2}/")

        for svc, svc_lines in standalone_services.items():
            block = "\n".join(svc_lines)
            self.assertRegex(block, r'(?m)^\s*user:\s*["\']?10001:10001["\']?\s*$', f"{svc}: missing 10001:10001 user")
            self.assertIn("no-new-privileges:true", block, f"{svc}: missing no-new-privileges:true")
            self.assertRegex(block, r"(?ms)cap_drop:\s*\n\s*-\s*ALL\b", f"{svc}: missing cap_drop ALL")
            self.assertRegex(block, r"(?m)^\s*read_only:\s*true\s*$", f"{svc}: missing read_only: true")
            tmp_match = re.search(r"(?m)^\s*-\s*/tmp:([^\s#]+)", block)
            self.assertIsNotNone(tmp_match, f"{svc}: missing /tmp tmpfs mount")
            assert tmp_match is not None
            for opt in ("nosuid", "nodev", "noexec"):
                self.assertIn(opt, tmp_match.group(1), f"{svc}: /tmp tmpfs missing {opt}")

            port_lines = re.findall(r"(?ms)^    ports:\s*\n((?:      -\s*[^\n]+\n?)+)", block)
            if svc == "test-client":
                self.assertEqual(port_lines, [], "test-client must not publish host ports")
                self.assertIn("testdata:/dicom/testdata", block)
            else:
                self.assertEqual(len(port_lines), 1, f"{svc}: expected ports block")
                entries = re.findall(r'^\s*-\s*["\']?([^"\'\n]+)["\']?\s*$', port_lines[0], flags=re.MULTILINE)
                self.assertTrue(entries, f"{svc}: empty ports block")
                for entry in entries:
                    self.assertTrue(
                        entry.startswith("${PACS_BIND_ADDR:-127.0.0.1}:"),
                        f"{svc}: port mapping must bind loopback by default, got {entry!r}",
                    )

        self.assertRegex(standalone_text, r"(?ms)^volumes:\n.*^  testdata:\s*$")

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
        self.assertEqual(len(rows), 15, f"Expected 15 registered docs, found {len(rows)}")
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
            self.assertRegex(
                text,
                r"(?m)^\s*workflow_dispatch:\s*$",
                f"{wf.name}: missing workflow_dispatch trigger",
            )
            lines = text.splitlines()
            in_jobs = False
            current_job: str | None = None
            job_blocks: dict[str, list[str]] = {}
            for line in lines:
                if re.match(r"^jobs:\s*$", line):
                    in_jobs = True
                    continue
                if in_jobs and line and not line[0].isspace() and not line.startswith("#"):
                    in_jobs = False
                    current_job = None
                    continue
                if not in_jobs:
                    continue
                job_match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
                if job_match:
                    current_job = job_match.group(1)
                    job_blocks[current_job] = []
                elif current_job is not None:
                    job_blocks[current_job].append(line)
            self.assertTrue(job_blocks, f"{wf.name}: no jobs found under jobs:")
            for job_id, job_lines in job_blocks.items():
                timeout_match = re.search(
                    r"(?m)^    timeout-minutes:\s*(\d+)\s*$",
                    "\n".join(job_lines),
                )
                self.assertIsNotNone(
                    timeout_match,
                    f"{wf.name} job {job_id}: missing explicit timeout-minutes",
                )
                assert timeout_match is not None
                timeout_val = int(timeout_match.group(1))
                self.assertTrue(
                    1 <= timeout_val <= 60,
                    f"{wf.name} job {job_id}: timeout-minutes {timeout_val} out of range 1..60",
                )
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

    def test_svg_presets_bilingual_usage_and_storescu_hygiene(self) -> None:
        for svg_rel in (
            "docs/assets/diagrams/multi-role-image-pattern.svg",
            "docs/assets/diagrams/multi-role-image-pattern-dark.svg",
        ):
            svg_text = (REPO_ROOT / svg_rel).read_text(encoding="utf-8")
            self.assertIn(
                "(+xs/+xt/+xr/+xd, -xs/-xt/-xr/-xd)",
                svg_text,
                f"{svg_rel} missing deflated (+xd/-xd) transfer syntax presets",
            )

        en_usage = (REPO_ROOT / "docs/05_usage_guide.md").read_text(encoding="utf-8")
        kr_usage = (REPO_ROOT / "docs/05_usage_guide.kr.md").read_text(encoding="utf-8")
        self.assertIn("05_usage_guide.kr.md", en_usage)
        self.assertIn("05_usage_guide.md", kr_usage)

        en_integ = (REPO_ROOT / "docs/13_pacs_integration_testing.md").read_text(encoding="utf-8")
        kr_integ = (REPO_ROOT / "docs/13_pacs_integration_testing.kr.md").read_text(encoding="utf-8")
        self.assertIn("13_pacs_integration_testing.kr.md", en_integ)
        self.assertIn("13_pacs_integration_testing.md", kr_integ)

        bare_testdata_hits: list[str] = []
        for md_path in sorted((REPO_ROOT / "docs").rglob("*.md")):
            if "archive" in md_path.relative_to(REPO_ROOT / "docs").parts:
                continue
            joined = re.sub(r"\\\n[ \t]*", " ", md_path.read_text(encoding="utf-8"))
            for lineno, line in enumerate(joined.splitlines(), 1):
                if "storescu" in line and re.search(r"/dicom/testdata/?(?:\s|$|&|;|'|\"|\))", line):
                    bare_testdata_hits.append(f"{md_path.relative_to(REPO_ROOT)}:{lineno}: {line.strip()}")
        self.assertEqual(
            bare_testdata_hits,
            [],
            f"storescu examples must target /dicom/testdata/{{ct,mr,cr}} (not bare /dicom/testdata/): {bare_testdata_hits}",
        )

    def test_active_markdown_internal_links_and_anchors(self) -> None:
        def slugify(text: str) -> str:
            t = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text.strip())
            protected: list[str] = []

            def _protect(match: re.Match[str]) -> str:
                protected.append(match.group(1) if match.lastindex else match.group(0))
                return f"\x00{len(protected) - 1}\x00"

            t = re.sub(r"`([^`]*)`", _protect, t)
            t = re.sub(r"\\([<>])", _protect, t)
            t = re.sub(r"<[^>]+>", "", t)
            t = re.sub(r"\x00(\d+)\x00", lambda m: protected[int(m.group(1))], t)
            t = re.sub(
                r"(?<!\w)(?:\*{1,2}|_{1,2}|~~)(?=\S)|(?<=\S)(?:\*{1,2}|_{1,2}|~~)(?!\w)",
                "",
                t,
            )
            t = t.lower()
            kept = "".join(ch for ch in t if ch.isalnum() or ch in ("-", "_", " "))
            return kept.replace(" ", "-")

        def non_fenced_lines(path: Path) -> list[tuple[int, str]]:
            out: list[tuple[int, str]] = []
            fence_char = ""
            fence_len = 0
            for idx, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                stripped = re.sub(r"^(?:\s*>[ \t]?)+", "", line).strip()
                m = re.match(r"^(`{3,}|~{3,})(.*)$", stripped)
                if fence_char:
                    if m and m.group(1)[0] == fence_char and len(m.group(1)) >= fence_len and not m.group(2).strip():
                        fence_char = ""
                        fence_len = 0
                    continue
                if m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
                    fence_char = m.group(1)[0]
                    fence_len = len(m.group(1))
                    continue
                out.append((idx, line))
            return out

        def headings_for(path: Path) -> set[str]:
            found: set[str] = set()
            counts: dict[str, int] = {}
            for _, line in non_fenced_lines(path):
                m = re.match(r"^\s*#{1,6}\s+(.+?)(?:\s+#+)?\s*$", line)
                if m:
                    base = slugify(m.group(1))
                    n = counts.get(base, 0)
                    counts[base] = n + 1
                    found.add(f"{base}-{n}" if n else base)
            return found

        active_md: list[Path] = sorted(REPO_ROOT.glob("*.md"))
        for p in sorted((REPO_ROOT / "docs").rglob("*.md")):
            if "archive" not in p.relative_to(REPO_ROOT / "docs").parts:
                active_md.append(p)

        headings_cache: dict[Path, set[str]] = {}
        broken: list[str] = []
        link_re = re.compile(r"\[([^\]]*)\]\(([^)]+)\)")

        for md_path in active_md:
            rel = md_path.relative_to(REPO_ROOT)
            for lineno, line in non_fenced_lines(md_path):
                visible = re.sub(r"`[^`]*`", "", line)
                for m in link_re.finditer(visible):
                    raw_url = m.group(2).strip().split()[0].strip("<>")
                    if not raw_url or raw_url.startswith(("http://", "https://", "mailto:", "ftp:", "tel:", "data:")):
                        continue
                    path_part, _, frag = raw_url.partition("#")
                    target = (md_path.parent / path_part).resolve() if path_part else md_path.resolve()
                    if not target.exists():
                        broken.append(f"{rel}:{lineno}: missing target {raw_url}")
                        continue
                    if frag and target.suffix.lower() == ".md":
                        if target not in headings_cache:
                            headings_cache[target] = headings_for(target)
                        if frag.lower() not in headings_cache[target]:
                            broken.append(f"{rel}:{lineno}: missing anchor #{frag} in {target.relative_to(REPO_ROOT)}")

        self.assertEqual(broken, [], f"Broken internal Markdown links/anchors: {broken}")


if __name__ == "__main__":
    unittest.main()
