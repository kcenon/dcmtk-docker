# Release Process

This project uses a three-tier branch model and cuts versioned releases on
`main`. The procedure below keeps `VERSION`, `CHANGELOG.md`, git tags, and the
published GHCR image in sync on every release so downstream consumers receive an
immutable, verified release boundary.

## Branch model

- **feature branches** (`feat/*`, `fix/*`, `docs/*`, `test/*`) — branched from
  `develop`.
- **develop** — integration branch; feature PRs squash-merge here after CI passes.
- **main** — the published default branch; carries tagged releases only.
  Protected; never pushed to directly.

## Cutting a release (`develop` → `main`)

1. Ensure `develop` is green and all release-milestone issues are closed or
   referenced with `Closes #<n>` in the release PR targeting `main`.
2. **Bump the version** (via PR to `develop`): set `VERSION` to `X.Y.Z`
   (SemVer — MINOR for new features, PATCH for fixes), and update the README
   status line release link to `vX.Y.Z` (`scripts/readme_lint.py` fails while
   they differ), along with version badges in active architecture docs/SVGs,
   `SECURITY.md`, `AGENTS.md`, `docs/12_development.md`, and
   `.github/ISSUE_TEMPLATE/bug_report.yml` (enforced by
   `scripts/tests/test_governance_docs.py`).
3. **Roll the changelog**: in `CHANGELOG.md`, rename `[Unreleased]` entries
   under `## [X.Y.Z] - YYYY-MM-DD`, keep a fresh empty `## [Unreleased]` above
   it, and refresh the compare links at the bottom of the file.
4. **Promote to `main` cleanly**: open a release PR from `develop` to `main`
   and merge with a **merge commit** (`gh pr merge <pr> --merge`), NEVER
   `--squash` and NEVER direct-push or force-push. Preserving `develop`'s
   ancestry on `main` guarantees subsequent promotion PRs merge cleanly without
   artificial conflicts or history rewrites. Do **not** delete `develop`.
5. **Tag** the promoted merge commit on `main` with an annotated tag:
   ```bash
   git checkout main && git pull --ff-only origin main
   git tag -a vX.Y.Z -m "Release X.Y.Z"
   git push origin vX.Y.Z
   ```
   Pushing `vX.Y.Z` triggers `.github/workflows/release-image.yml`, which first
   runs a `verify-tag` preflight gate asserting that `vX.Y.Z` matches `VERSION`,
   has a dated `CHANGELOG.md` entry, and is an ancestor of `origin/main` before
   performing a native single-build scan-then-push flow on both `linux/amd64` and
   `linux/arm64` (`ubuntu-latest` and `ubuntu-24.04-arm`): each architecture
   image is built once with OCI labels, checked for container hygiene and dpkg
   manifest capture (`verify-image-hygiene` producing `dpkg-manifest-<arch>.txt`),
   scanned by Trivy (full `CRITICAL,HIGH` report logged and uploaded as
   severity-filtered Code Scanning SARIF `trivy-dcmtk-docker-<arch>` via
   `limit-severities-for-sarif: true`, fixable `CRITICAL,HIGH` gated),
   exported with an SPDX SBOM + SARIF + dpkg manifest artifact
   (`release-evidence-<arch>`), pushed to `ghcr.io/kcenon/dcmtk-docker` by exact
   scanned digest, and signed with GitHub Artifact Attestations
   (`actions/attest-build-provenance` + `actions/attest` for SPDX SBOMs; verify
   per-arch SBOMs with
   `gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker@<arch-digest> --owner kcenon --predicate-type https://spdx.dev/Document`).
   `publish-manifest` then assembles the multi-arch OCI
   index under `vX.Y.Z`, `X.Y.Z`, `X.Y`, `latest`, and `sha-<short>` and signs
   index provenance (verifiable with
   `gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker:vX.Y.Z --owner kcenon`).
   Finally, `verify-published-image` closes the release loop automatically: it
   confirms unauthenticated anonymous OCI manifest access (`HTTP 200`), pulls
   `ghcr.io/kcenon/dcmtk-docker:vX.Y.Z` without registry login, runs hardened
   single-container `HEALTHCHECK` + `C-ECHO` and isolated
   `docker-compose.standalone.yml` runtime smoke, runs `gh attestation verify`
   on the index SLSA provenance and both `amd64`/`arm64` SPDX SBOMs, and writes
   a Markdown digest summary table to `$GITHUB_STEP_SUMMARY`.
   In parallel, promoting to `main` triggers `.github/workflows/security-scan.yml`
   to refresh `refs/heads/main` Trivy SARIF analyses across `amd64` and `arm64`.
6. **Publish GitHub Release with standalone Compose asset & verify**: create the
   GitHub Release for `vX.Y.Z` matching `CHANGELOG.md` notes and attach
   `docker-compose.standalone.yml` as an immutable release asset so external
   consumers can fetch
   `https://github.com/kcenon/dcmtk-docker/releases/download/vX.Y.Z/docker-compose.standalone.yml`:
   ```bash
   gh release create vX.Y.Z docker-compose.standalone.yml \
     --target main --title "vX.Y.Z" --notes-file release-notes.md
   ```
   Verify all 5 jobs of the `Release OCI Image` workflow (including
   `verify-published-image` and its `$GITHUB_STEP_SUMMARY` digest table) succeed.
7. **Keep `develop` aligned without force pushes**: if `main` receives a
   release commit (`--merge` or hotfix) that `develop` lacks, open a normal PR
   from `main` to `develop` (or fast-forward via PR) so `origin/main` remains an
   ancestor of `origin/develop`. Never modify branch protection rules to allow
   force pushes or rewrite published history on `develop` or `main`.

## Downstream immutable pinning contract

Downstream repositories (such as `pacs_system`, `pacs_bridge`, and
`dicom_viewer`) should pin a published release commit SHA or immutable GHCR
digest rather than an unmerged feature commit:

- **Git checkout pin**: target an annotated release tag commit on `main` (for
  example in `pacs_system/validation/dcmtk/lock.json`).
- **OCI image pin**: reference `ghcr.io/kcenon/dcmtk-docker:vX.Y.Z@sha256:...`
  verified by `release-image.yml`.

## Invariants

- `main` and `develop` are protected; direct pushes and force pushes are
  forbidden on both branches.
- Every release commit on `main` carries `LICENSE`, `VERSION`, `CHANGELOG.md`,
  and synchronized README release links.
- Commit messages, issues, PRs, and code comments use ASCII English; no AI
  attribution is permitted.

> **Protection status:** `main` and `develop` require pull requests before
> merging, enforce `strict: true` (branch must be up to date), enforce rules for
> administrators (`enforce_admins: true`), require conversation resolution
> (`required_conversation_resolution: true`), forbid force-pushes and branch
> deletion, and pair with `.github/CODEOWNERS` ownership rules plus the active
> `Protect release tags` repository ruleset (`refs/tags/v*` forbids update and
> deletion with zero bypass actors). Because GitHub
> prohibits self-approval on a single-maintainer repository,
> `required_approving_review_count` is `0`, compensated by `enforce_admins: true`,
> `strict: true`, `required_conversation_resolution: true`, `.github/CODEOWNERS`,
> and all 33 required CI contexts. GitHub Actions enforces
> `allowed_actions: selected` (GitHub-owned, verified creators, and an explicit
> allowlist) alongside `sha_pinning_required: true` across the repository.
>
> **Required checks (33 contexts):** `develop` and `main` require every check from
> `Test Isolation` (including `build shared CI image`, `arm64 native runtime smoke`
> with native `arm64` Trivy CVE gating and `image-security-evidence-arm64`,
> `compressed syntax (deflated)`, and `test-protocol-coverage.sh (isolated)`),
> `Host tests` (`host-tests`, including `test_governance_docs.py`),
> `Static Analysis` (`shellcheck`, `hadolint`, and SHA256-verified +
> composite-action ShellCheck + SHA-pin-checked `actionlint`), `Documentation Audit`, and
> `GitGuardian Security Checks`. `Scheduled Security Scan` (running on `main`
> pushes, Monday schedule, and manual dispatch with `CRITICAL,HIGH`-filtered Code
> Scanning SARIF upload) and `Release OCI Image` (`verify-tag` metadata/`main`
> ancestry gate + `CRITICAL,HIGH`-filtered `trivy-dcmtk-docker-<arch>` SARIF +
> `actions/attest` SBOM/provenance on release tags) run automatically on their
> configured triggers. Do not rename or
> drop existing `Test Isolation` job display `name:` strings without updating
> branch protection in sync. Inspect live rules with
> `gh api repos/kcenon/dcmtk-docker/branches/<branch>/protection`.

## Verifying after a release

```bash
git show main:VERSION                       # the new X.Y.Z
git describe --tags origin/main             # vX.Y.Z
git show main:LICENSE | head -n 5           # present
gh issue list --state open                  # milestone issues closed
gh run list -w "Release OCI Image" -L 1     # completed / success (all 5 jobs incl. verify-published-image)
gh release view vX.Y.Z --json tagName,isDraft,isPrerelease,assets,url
curl -fsSLI -o /dev/null -w '%{http_code}\n' \
  https://github.com/kcenon/dcmtk-docker/releases/download/vX.Y.Z/docker-compose.standalone.yml
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker:vX.Y.Z --owner kcenon
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker@<arch-digest> --owner kcenon --predicate-type https://spdx.dev/Document
```
