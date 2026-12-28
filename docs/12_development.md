---
doc_id: "DCM-GUID-006"
doc_title: "Project Structure and Development"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# Project Structure and Development

Part of the dcmtk-docker documentation; start from the [README](../README.md).

## Project Structure

```
dcmtk-docker/
├── pacs.sh                             # CLI wrapper (./pacs.sh help)
├── Dockerfile                          # Single image: debian:trixie-slim + DCMTK 3.6.9 (non-root)
├── docker-compose.yml                  # 5 services, 1 network, 4 volumes
├── docker-compose.ghcr.yml             # Overlay: prebuilt multi-arch GHCR image
├── docker-compose.standalone.yml       # Standalone 5-service Compose (no host bind mounts)
├── docker-compose.ci-image.yml         # CI overlay: reuse shared pre-built image
├── docker-compose.restricted.yml       # Overlay: AE-whitelist (restricted) mode
├── docker-compose.tls.yml              # Overlay: secure DICOM (TLS) mode
├── env.default                         # Default environment values (copy to .env)
├── VERSION                             # Project version (single source of truth)
├── CHANGELOG.md                        # Release history (Keep a Changelog)
├── RELEASE.md                          # Release process (develop to main, tagging)
├── SECURITY.md                         # Security policy and upstream CVE triage
├── AGENTS.md                           # AI assistant architecture and constraint index
├── LICENSE                             # MIT license
├── .dockerignore                       # Build context exclusions
├── .shellcheckrc                       # ShellCheck configuration
├── .github/
│   ├── CODEOWNERS                      # Mandatory ownership rules
│   ├── PULL_REQUEST_TEMPLATE.md        # PR verification checklist
│   ├── dependabot.yml                  # Weekly GitHub Actions + Docker updates
│   ├── ISSUE_TEMPLATE/                 # Bug report and advisory redirect config
│   ├── actions/                        # Reusable composite actions (CI image, image hygiene, wait, wipe)
│   └── workflows/                      # Isolation, static-analysis, doc-audit, host-tests, security-scan, release-image CI
├── CLAUDE.md                           # Local repository instruction pointer
├── README.md                           # Entry page: status, quick start, docs links
├── README.kr.md                        # Korean entry page
├── patches/                            # Patches applied to Debian DCMTK sources
├── config/
│   ├── dcmqrscp-primary.cfg.template              # Primary PACS config template
│   ├── dcmqrscp-secondary.cfg.template            # Secondary PACS config template
│   ├── dcmqrscp-primary-restricted.cfg.template   # Primary, AE-whitelist variant
│   ├── dcmqrscp-secondary-restricted.cfg.template # Secondary, AE-whitelist variant
│   └── dcmqrscp-production.cfg.example            # AE-whitelist reference config
├── scripts/
│   ├── ci_runtime_changes.py           # Classify changes for Docker CI
│   ├── entrypoint.sh                   # Role-based startup dispatcher
│   ├── fixture-manifest.sh             # Shared fixture identity (SSOT)
│   ├── gen-certs.sh                    # Self-signed TLS test certificates
│   ├── generate-test-data.sh           # Synthetic DICOM generation
│   ├── generate-worklist.sh            # Modality Worklist (.wl) generation
│   ├── healthcheck-container.sh        # Role-aware Dockerfile HEALTHCHECK dispatcher
│   ├── healthcheck-pacs.sh             # Runtime-aware PACS healthcheck (cleartext/restricted/mTLS)
│   ├── inject-extra-peers.sh           # Ad-hoc C-MOVE HostTable injection
│   ├── pacs-storage-recovery.sh        # Startup sweep, collision-safe quarantine, and index.dat recovery
│   ├── pixel-data-profile.sh           # Shared PixelData profile defaults
│   ├── readme_lint.py                  # README policy lint (CI only, not in the image)
│   ├── test-load-verdict.sh            # Classify load test results
│   ├── test-negative-verdicts.sh       # Host-side negative mutation regressions
│   ├── test-storage-recovery.sh        # Verify storage recovery behavior
│   ├── wait-for-pacs.sh                # Readiness polling
│   └── tests/
│       ├── test_ci_runtime_changes.py  # Tests for CI runtime path classification
│       ├── test_entrypoint_recovery.py # Unit tests for storage sweep, quarantine, and index rebuild
│       ├── test_governance_docs.py     # Unit tests for VERSION SSOT, docs registry, workflows, attribution
│       ├── test_healthcheck_container.py # Unit tests for healthcheck-container.sh
│       ├── test_healthcheck_pacs.py    # Unit tests for healthcheck-pacs.sh
│       ├── test_pacs_cli.py            # Tests for pacs.sh CLI forwarding
│       ├── test_pacs_compose_files.py  # Tests for Compose overlay preservation
│       ├── test_readme_lint.py         # Behavior tests for readme_lint.py
│       └── test_wait_for_pacs.py       # Unit tests for wait-for-pacs.sh (-aet / fail-closed TLS)
├── data/
│   └── dicom-templates/                # dump2dcm reference templates
│       ├── ct-template.dump
│       ├── mr-template.dump
│       └── cr-template.dump
├── tests/
│   ├── test-echo.sh                    # C-ECHO tests
│   ├── test-store.sh                   # C-STORE tests
│   ├── test-find.sh                    # C-FIND tests
│   ├── test-move.sh                    # C-MOVE tests
│   ├── test-get.sh                     # C-GET tests
│   ├── test-pixeldata.sh               # PixelData smoke tests
│   ├── test-transfer-syntax.sh         # Transfer-syntax compatibility tests
│   ├── test-load-smoke.sh              # Operational load smoke tests
│   ├── test-protocol-coverage.sh       # Deep IOD, UTF-8, private tag, PDU, and edge-case tests
│   ├── test-concurrent-store.sh        # Concurrent C-STORE tests
│   ├── test-restricted-mode.sh         # AE-whitelist rejection tests
│   ├── test-worklist.sh                # Modality Worklist (findscu -W) tests
│   ├── test-adhoc-peers.sh             # Ad-hoc C-MOVE peer injection tests
│   ├── test-adhoc-cmove.sh             # Ad-hoc C-MOVE end-to-end delivery test
│   ├── test-generator-reuse.sh         # Fixture generator reuse/rewrite checks
│   ├── test-tls.sh                     # TLS secure-transport tests
│   ├── test-tls-runtime.sh             # TLS runtime validation tests
│   ├── compressed-transfer-helpers.sh  # Shared compressed transfer helpers
│   ├── integrity-helpers.sh            # Shared fixture integrity checks
│   ├── test-helpers.sh                 # Shared test helpers
│   └── test-all.sh                     # Full test suite runner
└── docs/
    ├── README.md                       # SSOT documentation registry (DCM-*)
    ├── ARCHITECTURE.md                 # Active v0.9.0 architecture (English)
    ├── ARCHITECTURE.kr.md              # Active v0.9.0 architecture (Korean)
    ├── ECOSYSTEM.md                    # 14-repository kcenon ecosystem integration
    ├── 05_usage_guide.md
    ├── 05_usage_guide.kr.md            # Korean usage manual
    ├── 06_dcmqridx_behavior.md
    ├── 07_dicom_operations.md
    ├── 08_test_suite.md
    ├── 09_configuration.md
    ├── 10_security.md
    ├── 11_troubleshooting.md
    ├── 12_development.md
    ├── 13_pacs_integration_testing.md  # External PACS integration guide (English)
    ├── 13_pacs_integration_testing.kr.md # External PACS integration guide (Korean)
    ├── archive/                        # Archived 0.1.0 baseline docs (Deprecated)
    │   ├── 01_research_dcmtk_dicom.md
    │   ├── 02_research_docker_approaches.md
    │   ├── 03_architecture_design.md
    │   └── 04_work_plan.md
    ├── assets/
    │   └── diagrams/                   # Declarative light/dark SVG diagrams
    └── contributing/
        └── README_POLICY.md
```

## Development

### Rebuild after changes

```bash
# Rebuild image and restart all services
docker compose up -d --build

# Rebuild and restart a specific service
docker compose up -d --build pacs-server
```

### Custom entrypoint

Run any command using the `custom` role:

```bash
docker compose run --rm -e ROLE=custom test-client dcmdump /dicom/testdata/ct/ct_pat001_1.dcm
```

### Inspect DICOM files

```bash
# Dump file contents
docker compose exec test-client dcmdump /dicom/testdata/ct/ct_pat001_1.dcm

# Dump specific tags
docker compose exec test-client dcmdump +P PatientName +P StudyInstanceUID \
    /dicom/testdata/ct/ct_pat001_1.dcm
```
