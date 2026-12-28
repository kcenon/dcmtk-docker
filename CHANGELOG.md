# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.9.0] - 2026-12-28

### Added
- Self-contained OCI image distribution: un-ignored `tests/` in `.dockerignore`, baked `/tests/*.sh` (`root:root`, `0755`) and `VERSION` (`/usr/share/doc/dcmtk/dcmtk-docker-version.txt`, `0644`) into `Dockerfile`, added role-aware `scripts/healthcheck-container.sh` (`pacs-server`, `storescp` cleartext/mTLS, `worklist`, `test-client`, `custom`, fail-closed unknown/empty `ROLE`) with a native `Dockerfile` `HEALTHCHECK`, and extended `.github/actions/verify-image-hygiene/action.yml` across `amd64` and `arm64`. (#214, #220)
- Container-first Compose consumption modes: added `docker-compose.ghcr.yml` (prebuilt GHCR overlay composable with TLS/restricted overlays), zero-clone `docker-compose.standalone.yml` (no host bind mounts, named `testdata:/dicom/testdata` volume, `10001:10001` non-root hardening, loopback `PACS_BIND_ADDR:-127.0.0.1`), `PACS_USE_GHCR`/`PACS_GHCR_IMAGE`/`PACS_IMAGE_TAG`/`PACS_PULL_POLICY` in `env.default`, and `./pacs.sh up [--ghcr | --pull | --build]` with automatic `--no-build` label preservation across `up`, `reset`, and `add-peer`. (#215, #221)
- Closed-loop container distribution CI verification: added hardened single-container `docker run` built-in `HEALTHCHECK` + `C-ECHO` and isolated standalone `docker-compose.standalone.yml` smoke gates to `.github/workflows/test-isolation.yml`, and added `verify-published-image` (`timeout-minutes: 15`) to `.github/workflows/release-image.yml` covering unauthenticated GHCR manifest HTTP 200 checks, live pulled standalone runtime smoke, SLSA/SPDX `gh attestation verify`, and `$GITHUB_STEP_SUMMARY` digest tables. (#216, #222)
- Stdlib-only host unit and governance tests: added `scripts/tests/test_healthcheck_container.py`, expanded `scripts/tests/test_pacs_compose_files.py` and `scripts/tests/test_pacs_cli.py` for GHCR CLI flags and `--no-build` label preservation, and extended `scripts/tests/test_governance_docs.py` to enforce `VERSION` tag parity across `docker-compose.ghcr.yml`, `docker-compose.standalone.yml`, and `env.default` plus standalone Compose security/zero-bind-mount invariants. (#217, #223)

### Documentation
- Documented all 3 container consumption paths (single-container hardened `docker run`, standalone `docker-compose.standalone.yml` release asset, and repository checkout `./pacs.sh up --ghcr` vs `./pacs.sh up`), `gh attestation verify` workflows, and `docker-compose.standalone.yml` GitHub Release asset attachment across `README.md`, `README.kr.md`, `docs/05_usage_guide.md`, `docs/05_usage_guide.kr.md`, `docs/13_pacs_integration_testing.md`, `docs/13_pacs_integration_testing.kr.md`, `docs/09_configuration.md`, `docs/ARCHITECTURE.md`, `docs/ARCHITECTURE.kr.md`, `docs/12_development.md`, `AGENTS.md`, `SECURITY.md`, and `RELEASE.md`, synchronized to `v0.9.0`. (#218)

## [0.8.1] - 2026-12-28

### Changed
- Added manual `workflow_dispatch` parity to `.github/workflows/host-tests.yml` and explicit job-level `timeout-minutes` bounds across all six GitHub Actions workflows, enforced by `scripts/tests/test_governance_docs.py`. (#211)

### Documentation
- Added the bilingual PACS Integration Testing Guide (`docs/13_pacs_integration_testing.md`, `DCM-INTR-002` and `docs/13_pacs_integration_testing.kr.md`, `DCM-INTR-003`) covering host/`dicom-net`/C-MOVE callback topologies (including Linux `host-gateway`), deterministic `OID_ROOT` dataset/MWL contracts, Viewer/Modality/PACS playbooks, foreign-PACS test execution, external mTLS client cert export, restricted-mode PTR setup, per-test state reset, and prebuilt GHCR CI templates; registered in `docs/README.md` (`15` active documents), `README.md`, `README.kr.md`, `docs/ECOSYSTEM.md`, `docs/05_usage_guide*.md`, `docs/07_dicom_operations.md`, and `docs/12_development.md`. (#212)
- Added the Korean usage manual (`docs/05_usage_guide.kr.md`, `DCM-GUID-008`) paired bidirectionally with `docs/05_usage_guide.md` (`DCM-GUID-001`) and registered in `docs/README.md`, `README.md`, `README.kr.md`, and `docs/12_development.md`. (#210)
- Fixed bare `/dicom/testdata/` `storescu +sd +r` examples across `docs/05_usage_guide.md`, `docs/07_dicom_operations.md`, and `docs/11_troubleshooting.md` to target `/dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr` so non-DICOM `dicom-templates/*.dump` files never abort directory sends. (#210)
- Added runnable `C-GET` (`getscu`) and `Modality Worklist` (`findscu -v -W`) operation sections to `docs/05_usage_guide.md` and `docs/07_dicom_operations.md`, added the 3 missing `./pacs.sh test` targets (`worklist`, `adhoc-peers`, `concurrent-store`) to `docs/08_test_suite.md`, refreshed `docs/contributing/README_POLICY.md` to match the unconditional `Documentation Audit` workflow, updated `multi-role-image-pattern{,-dark}.svg` with `+xd`/`-xd` and `pacs-storage-recovery.sh`, and extended `scripts/tests/test_governance_docs.py` with SVG preset parity, bare `storescu` guard, bilingual usage-guide parity, CI `ref:` pin parity, and internal Markdown link/anchor verification. (#210)

## [0.8.0] - 2026-12-28

### Added
- `deflated` lossless transfer syntax preset (`Deflated Explicit VR Little Endian`, `1.2.840.10008.1.2.1.99`, `dcmqrscp`/`storescp` `+xd`, outgoing C-MOVE `-xd`, `dcmconv +td`/`+te`) across `scripts/entrypoint.sh`, `env.default`, `tests/compressed-transfer-helpers.sh`, and CI (`compressed syntax (deflated)` enforced as the 33rd required branch-protection context on `develop` and `main`). (#206)
- `AETable` storage quota boundary verification (`Case 15` in `tests/test-protocol-coverage.sh`) running an ephemeral container-local `dcmqrscp` (`RW (2, 16kb) ANY`) to assert `MaxStudies=2` FIFO oldest-study eviction and `MaxBytesPerStudy=16kb` `0xA700` `OutOfResources` refusal without evicting existing studies or destabilizing the SCP. (#206)
- Modality Worklist (`wlmscpfs`) query depth in `tests/test-worklist.sh`: SPS `ScheduledProcedureStepStartDate` closed range (`20240101-20240228`), `PatientName` wildcard (`DOE*`), and `AccessionNumber` exact filtering. (#206)
- `verify-tag` release preflight job in `.github/workflows/release-image.yml` validating SemVer `vX.Y.Z == VERSION`, dated `CHANGELOG.md` entry, and `origin/main` ancestry before building or pushing GHCR images, paired with PR-level native `arm64` Trivy CVE gating (`ignore-unfixed: true`) and `image-security-evidence-arm64` in `.github/workflows/test-isolation.yml` and composite-action ShellCheck coverage in `.github/workflows/static-analysis.yml`. (#202)
- Automated governance and documentation parity unit test suite (`scripts/tests/test_governance_docs.py`) validating `VERSION` SSOT alignment across Markdown/SVG/issue-template assets, `docs/README.md` registry & YAML frontmatter completeness, Trivy SARIF/attestation workflow invariants, and attribution hygiene.

### Changed
- Migrated deprecated `actions/attest-sbom` to SHA-pinned `actions/attest@v4.2.2` in `.github/workflows/release-image.yml` and enabled `limit-severities-for-sarif: true` on all Trivy SARIF upload steps in `security-scan.yml` and `release-image.yml` to eliminate low/medium Code Scanning alert noise. (#202)
- Upgraded `scripts/pacs-storage-recovery.sh` to recursively scan nested `seed/` fixtures alongside depth-1 C-STORE objects via pure `perl-base` (no `File::Find` dependency) and `dcmdump -q`, self-heal damaged `seed/` trees gated on `PACS_SEED_DAMAGED` with `seed/` files ordered before depth-1 stored files in `dcmqridx`, and write `.indexed` (`scripts/entrypoint.sh`) and `.worklist.sig` (`scripts/generate-worklist.sh`) atomically via `mktemp` + `mv -f`. (#205)

### Fixed
- Delimiter-anchored localhost SAN matching (`DNS:localhost` / `IP Address:127.0.0.1`) in `scripts/healthcheck-pacs.sh` to eliminate prefix lookalike matches (`localhost.evil.com`), atomic same-volume `install_atomic` staging in `scripts/gen-certs.sh` with octal permission and zero leftover `.tmp.*` assertions in `tests/test-tls-runtime.sh`, and live `openssl s_client -verify_hostname` checks across all three TLS SCPs in `tests/test-tls.sh`. (#203)
- Pruned stale `/tmp/<suite>-*` workspaces at suite start in `tests/test-get.sh`, `tests/test-tls.sh`, and `tests/test-transfer-syntax.sh` to prevent `256m` `/tmp` tmpfs exhaustion across repeated runs, fixed `./pacs.sh echo` to honor custom non-loopback `PACS_BIND_ADDR`, double-quoted multi-peer `EXTRA_PEERS` values in `./pacs.sh add-peer`, and added `docker compose down -v` teardown to `test-tls-skip` in `.github/workflows/test-isolation.yml`. (#202, #204)

### Documentation
- Synchronized `VERSION`, `CHANGELOG.md`, `README.md`, `README.kr.md`, `SECURITY.md`, `RELEASE.md`, `AGENTS.md`, `docs/README.md`, `docs/ARCHITECTURE.md`, `docs/ARCHITECTURE.kr.md`, `docs/ECOSYSTEM.md`, `docs/contributing/README_POLICY.md`, `docs/05_usage_guide.md` through `docs/12_development.md`, `.github/ISSUE_TEMPLATE/bug_report.yml`, and all versioned light/dark architecture SVGs for `v0.8.0` (including the hardened `pacs-server-3` example, SHA-pinning CI guidance, and `-DDCMTK_WITH_ICU=OFF` ISO 2022 character-set matching boundary).

## [0.7.0] - 2026-12-27

### Added
- Runtime-aware, overlay-order-independent PACS healthcheck (`scripts/healthcheck-pacs.sh`) with unit coverage (`scripts/tests/test_healthcheck_pacs.py`), switching automatically across permissive `echoscu`, restricted cleartext `nc -z`, and fail-closed mTLS `openssl s_client` with SAN-driven `-verify_hostname`/`-verify_ip` and `-verify_return_error` while preserving `pacs-server` `start_period: 180s` in either `-f` overlay order. (#195)
- Shared container hygiene composite action (`.github/actions/verify-image-hygiene`) wired into `test-isolation.yml`, `security-scan.yml`, and `release-image.yml`, capturing `dpkg-manifest-<arch>.txt` build inventories and adding automatic `main` push and release-tag Trivy SARIF uploads to GitHub Code Scanning. (#196)
- Storage recovery helper (`scripts/pacs-storage-recovery.sh`) and host unit tests (`scripts/tests/test_entrypoint_recovery.py`) performing single-pass O(1) Perl Part 10 sweeps, collision-safe `.corrupt/*.corrupt` quarantine, and startup `dcmqridx -p` `index.dat` parity verification with automatic rebuild across both `pacs-server` and `pacs-server-2`. (#197)
- Fail-closed mTLS support in `tests/test-protocol-coverage.sh` (enabled for `./pacs.sh test protocol-coverage` on active TLS stacks and wired into CI `test-tls-serving`), plus Korean UTF-8 Hangul `PatientName` C-FIND positive/negative matching (Case 4), Patient Root (`-P`) `PATIENT`-level C-GET retrieval (Case 13), and invalid `QueryRetrieveLevel` rejection with post-rejection health verification (Case 14). (#198)

### Fixed
- Routed `./pacs.sh echo` for `pacs-server` and `pacs-server-2` through `test-client` under active restricted overlays even when host `echoscu` is installed, and fixed IP-only `TLS_SERVER_SAN` certificate idempotency checks in `scripts/gen-certs.sh` (`DNS:|IP Address:`). (#195)

### Security
- Hardened live GitHub Actions repository policy to `allowed_actions: selected` (GitHub-owned, verified creators, and an explicit action allowlist) alongside `sha_pinning_required: true`, and verified reversed `tls + restricted` overlay ordering and restricted `./pacs.sh echo` in CI. (#195, #196)

### Documentation
- Synchronized `VERSION`, `README.md`, `README.kr.md`, `SECURITY.md`, `RELEASE.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/ARCHITECTURE.kr.md`, `docs/05_usage_guide.md`, `docs/06_dcmqridx_behavior.md`, `docs/07_dicom_operations.md`, `docs/08_test_suite.md`, `docs/10_security.md`, `docs/11_troubleshooting.md`, `docs/12_development.md`, `.github/ISSUE_TEMPLATE/bug_report.yml`, and light/dark architecture SVGs for `v0.7.0`, including candid documentation of the solo-maintainer branch-review posture and compensating CI/admin controls in `RELEASE.md`.

## [0.6.0] - 2026-12-27

### Added
- Ephemeral CA lifecycle and split-volume mTLS hardening (`scripts/gen-certs.sh`, `docker-compose.tls.yml`, `tests/test-tls-runtime.sh`): `ca-key.pem` is created inside an ephemeral `0700` temp dir and destroyed immediately after signing, legacy `ca-key.pem` files trigger regeneration, expired or `TLS_SERVER_SAN`-drifted certificates renew cleanly, `openssl s_client -verify_return_error` healthchecks let `docker-compose.tls.yml` stack cleanly with `docker-compose.restricted.yml`, and GitHub Private Vulnerability Reporting is enabled. (#187)
- Native `linux/arm64` runtime smoke CI job (`test-arm64-smoke` on `ubuntu-24.04-arm` running the full suite plus standalone TLS runtime), Trivy SARIF upload to GitHub Code Scanning (`security-scan.yml`), container hygiene/arch checks in `security-scan.yml` and `release-image.yml`, hash-pinned `PyYAML==6.0.5` (`--require-hashes --no-deps`) in `doc-audit.yml`, and documented upstream unfixed CVE triage policy in `SECURITY.md`. (#188)
- Encapsulated PDF (`EncapsulatedPDFStorage` with `dcm2pdf` payload SHA-256 verification), DICOM `List-of-UID` (`\`) and `PatientBirthDate`/`StudyTime` range queries, 250-instance `C-FIND-CANCEL` (`0xFE00`) early termination, unrecognized SOP Class rejection, and 12-way concurrent `C-ECHO`/`C-FIND` burst verification in `tests/test-protocol-coverage.sh` Cases 9-12. (#191)
- Startup and pre-rebuild `.corrupt/*.corrupt` quarantine for malformed `.dcm` files in `scripts/entrypoint.sh` (excluded from `dcmqridx` discovery), plus active-load `SIGKILL` recovery, corrupt-blob quarantine, and external non-seed study preservation across `OID_ROOT`/`WLM_STATION_AE` re-seeding in `scripts/test-storage-recovery.sh`. (#190)

### Fixed
- Fail-closed TLS readiness, `--no-tls`, and `-aet "${CALLING_AE}"` enforcement in `scripts/wait-for-pacs.sh` (verified by `scripts/tests/test_wait_for_pacs.py` and the `wait-tls-missing-certs` case in `scripts/test-negative-verdicts.sh`), removed blind `storescu || true` / `sleep 1` masks in `tests/test-helpers.sh` and `tests/test-store.sh`, guarded `pacs.sh test` against running cleartext suites on an active TLS stack, and added PR-only `concurrency` groups across CI workflows. (#189)
- Restricted `scripts/generate-test-data.sh` fixture discovery with `-type f` and aligned `tests/test-all.sh` fallback wait loop with Calling AE / TLS semantics. (#189, #190)

### Security
- Enforced `"arm64 native runtime smoke"` as the 32nd required branch-protection context across `develop` and `main`, removed obsolete `PACS_PEERS_MODE` references from `config/dcmqrscp-primary-restricted.cfg.template`, and verified combined `restricted + tls` runtime rejection (`Rogue_SCU` rejected with `Called AE Title Not Recognized`). (#187)

### Documentation
- Updated `VERSION`, `RELEASE.md`, `SECURITY.md`, `AGENTS.md`, `README.md`, `README.kr.md`, `docs/ARCHITECTURE.md`, `docs/ARCHITECTURE.kr.md`, `docs/06_dcmqridx_behavior.md`, `docs/07_dicom_operations.md`, `docs/08_test_suite.md`, `docs/10_security.md`, `docs/12_development.md`, `.github/ISSUE_TEMPLATE/bug_report.yml`, and all light/dark architecture SVGs to reflect `v0.6.0` non-root `test-client`, multi-service mTLS, supply-chain hardening, persistence boundaries, and protocol coverage. (#187, #188, #189, #190, #191)

## [0.5.0] - 2026-12-27

### Added
- Native multi-arch OCI release pipeline (`.github/workflows/release-image.yml`) building `linux/amd64` and `linux/arm64` on native GitHub runners with single-build scan-then-push integrity, SLSA build provenance (`actions/attest-build-provenance`), and SPDX SBOM attestations (`actions/attest-sbom`), plus weekly Trivy monitoring (`.github/workflows/security-scan.yml`) and `.github/dependabot.yml`. (#179)
- Dedicated security disclosure policy (`SECURITY.md`), opt-in fail-fast strict/inbound flags (`EXTRA_PEERS_ALLOW_INBOUND`, `EXTRA_PEERS_STRICT`) for ad-hoc peers, and live container security/host hardening verification in CI (`ReadonlyRootfs=true`, `cap_drop=ALL`, non-root UID, `noexec` `/tmp`). (#180)
- Deep DICOM protocol coverage suite (`tests/test-protocol-coverage.sh`, `./pacs.sh test protocol-coverage`) testing RGB Secondary Capture, 4-frame UltrasoundMultiframeImageStorage, BasicTextSRStorage, UTF-8 `ISO_IR 192`, private tags, `4096B` `MaxPDUSize` fragmentation, unsupported transfer syntax rejection, and duplicate SOP Instance UID overwrite, plus Patient Root Q/R, `?`/date-range filters, `IMAGE`-level C-MOVE/C-GET, and `MoveDestinationUnknown` refusal across `test-find.sh`, `test-move.sh`, and `test-get.sh`. (#183)
- Repository governance controls: `.github/CODEOWNERS`, `.github/PULL_REQUEST_TEMPLATE.md`, `.github/ISSUE_TEMPLATE/{config,bug_report}.yml`, inline SHA-pinned `.github/workflows/doc-audit.yml`, and automated SHA-pinning enforcement in `.github/workflows/static-analysis.yml`.

### Changed
- Enforced full least-privilege runtime hardening across all 5 containers (`test-client` now runs as `${HOST_UID:-10001}:${HOST_GID:-10001}` + group `10001`, `cap_drop: [ALL]`, `no-new-privileges:true`, `read_only: true`, explicit `noexec` `/tmp`), scoped `Dockerfile` `chown` exclusively to `/dicom` while keeping `/etc/dcmtk` `root:root`, symlinked `/usr/bin/dcmqrscp -> /usr/local/bin/dcmqrscp`, and trimmed host-only CI helpers via `.dockerignore`. (#179, #180)
- Expanded `docker-compose.tls.yml` mutual TLS (`+tls` / `+cf` / `-rc`) across `pacs-server`, `pacs-server-2`, and `storescp-receiver`, added `flock`-serialized `gen-certs.sh`, enabled fail-fast TLS readiness/routing in `pacs.sh echo` and `wait-for-pacs.sh`, and verified negative plaintext/rogue-CA rejections and mTLS C-MOVE. (#180, #181)
- Hardened `scripts/entrypoint.sh`, `scripts/generate-worklist.sh`, and `scripts/generate-test-data.sh` with startup 0-byte crash-orphan `.dcm` cleanup, full `seed/` + `index.dat` rebuild on `.indexed` signature changes, fail-fast `dcmqridx` error capture, `.worklist.sig` verification, exact 13-file `dcmdump` completeness validation, and simulated crash-orphan/live-load restart/re-seed recovery tests. (#182)
- Eliminated blind `sleep`s and weak assertions across `tests/test-{helpers,move,adhoc-cmove,find,store,tls,tls-runtime}.sh`, `pacs.sh`, and `scripts/test-negative-verdicts.sh` (`wait_for_receiver_count` polling, `find-positive-aborted` fault guard, atomic `awk` `.env` update, nonzero unhealthy timeout). (#181)

### Documentation
- Documented the protocol capability and boundary matrix in `docs/07_dicom_operations.md`, persistence/crash-recovery boundaries and `--fuzz=0` patch policy in `docs/06_dcmqridx_behavior.md` and `docs/08_test_suite.md`, non-root/mTLS security model in `docs/10_security.md` and `docs/ARCHITECTURE*.md`, and updated CI/governance invariants in `RELEASE.md`, `AGENTS.md`, `README.md`, and `README.kr.md`. (#179, #180, #181, #182, #183)

## [0.4.1] - 2026-12-27

### Fixed
- Fixed a 41-character commit SHA typo on `docker/login-action` in `.github/workflows/release-image.yml` by pinning verified `v4.8.0` commit `8aa5831fb8d48d8f76594c7ddde61ae58019f550`.

## [0.4.0] - 2026-12-27

### Added
- Static analysis CI workflow (`.github/workflows/static-analysis.yml`) enforcing `shellcheck`, `hadolint` (`failure-threshold: info`), and SHA256-verified `actionlint` across shell scripts, `Dockerfile`, and workflows, configured with `.shellcheckrc` (`external-sources=true`). (#169)
- OCI release workflow (`.github/workflows/release-image.yml`) on `v*` tags that builds the image, enforces a Trivy `CRITICAL`/`HIGH` vulnerability gate (`ignore-unfixed: true`), generates an SPDX SBOM artifact (`release-sbom`), and publishes signed provenance/SBOM attestations and tags to `ghcr.io/kcenon/dcmtk-docker`. (#169)
- Shared Compose overlay (`docker-compose.ci-image.yml`) and composite actions (`.github/actions/{load-ci-image,wait-for-scps,wipe-pacs-storage}`) so `Test Isolation` builds `dcmtk-docker:ci` once with Trivy CVE gating + SPDX SBOM (`image-security-evidence`) and shares the verified image across all 22 isolated jobs. (#169)
- Host negative verdict suite (`scripts/test-negative-verdicts.sh`) wired into CI `test-aggregator`, verifying restricted-mode rejection fails against permissive default `ANY`, unused/overflow port checks reject open ports, unknown Called AE failures turn zero-match C-FIND/MWL/C-MOVE verdicts red, and empty `0/0/0` or skip-only suites are handled accurately. (#141, #171)
- CI realistic PixelData (`PIXEL_DATA_PROFILE=realistic`, `PIXEL_RANGE_CHECK=true`) + C-GET PixelData SHA-256 verification inside `test-pixeldata`, plus live `./pacs.sh status`, `./pacs.sh echo` (all four SCPs including `mwl-server`), and non-root `./pacs.sh clean-data` checks inside `test-aggregator`. (#173)

### Changed
- Re-pinned `debian:trixie-slim` base digest in `Dockerfile`, added `apt-get upgrade -y --no-install-recommends`, `SHELL ["/bin/bash", "-o", "pipefail", "-c"]`, OCI metadata labels, and non-root numeric `USER 10001:10001`, reducing image CVE surface to 0 fixable `CRITICAL`/`HIGH` findings under Trivy. (#169)
- Pinned every external GitHub Action across `.github/workflows/` and `doc-audit.yml` (`common-system-ref`) to full 40-character commit SHAs. (#169)
- Replaced nested Bash pixel-generation loops in `scripts/generate-test-data.sh` with `perl` (`perl-base`) pack generators verified bit-identical by SHA-256 across gradient, CT, MR, and CR buffers. (#143, #172)
- Moved `pacs-server` seed generation out of `/dicom/testdata` into `${STORAGE_DIR}/${AE_TITLE}/seed` inside `pacs-data`, stored deterministic config hashes (`sig=<sha256>`) in `.indexed` to trigger automatic re-seeding on settings changes while still honoring 0-byte wipe markers from `wipe-pacs-storage` / `clean_pacs_storage`, and enabled `read_only: true` + `/tmp` tmpfs on `pacs-server`. (#143, #172)
- Updated `pacs.sh` so `cmd_up` and `cmd_test` wait for `ALL_SERVICES` (including `test-client` healthy) and fail non-zero on unhealthy services; extracted `resolve_stack_compose_files` (`strict` and `soft` modes) so `down` and `clean` preserve active overlays without deadlocking on missing/mismatched container labels; fixed `cmd_echo` to default port from `PACS1_HOST_PORT` and route `WLM_HOST_PORT` (`11115`) to `mwl-server`. (#141, #143, #171)
- Removed `--force-with-lease` history-rewrite steps from `RELEASE.md` in favor of merge-commit promotion (`develop` -> `main`), clean sync PRs, and immutable release/digest pinning guidelines.

### Fixed
- Eliminated tautological and masked test assertions across `tests/test-{echo,store,find,move,worklist,restricted-mode,pixeldata,adhoc-cmove,all}.sh`: replaced `99999` CLI overflow with `19999` TCP connection refusal; verified exact `Final Find/Move Response (Success)` and instance counts across manifest `(study, series)` pairs; checked all 13 CT/MR/CR instances and modality-transformed pixel ranges (`dcm2pnm -v --image-info`); used real fixture `.dcm` files for restricted C-STORE probes and expanded CI positive `C-STORE`/`C-FIND`/`C-MOVE`/`C-GET` verification under the restricted overlay; distinguished `[SKIP]` from `[PASS]` and failed empty `0/0/0` suites in `test-all.sh`. (#141, #171)
- Regenerated `patches/atomic-store-filenames.patch` with zero-fuzz Debian `3.6.9-5+deb13u3` context enforced by `patch --fuzz=0 -p1`, added per-PID re-seeding across `fork()`, `EINTR` retry alongside `EEXIST`, and `0640` file permissions; extended `patches/test-filename-reservation.cc` to verify first-attempt uniqueness across 16 same-second child processes and `0640` permissions. (#143, #172)
- Added aborted mid-dataset C-STORE cleanup verification (confirming zero 0-byte orphan `.dcm` files) and `GENERATE_TEST_DATA=false` recreation checks (`ReadonlyRootfs=true`) to `scripts/test-storage-recovery.sh`. (#143, #172)
- Corrected `.gitattributes` to enforce LF endings on source files while marking binary fixtures explicit, and resolved pre-existing ShellCheck warnings across test and helper scripts. (#169)

### Security
- Switched `PACS_BIND_ADDR` default from `0.0.0.0` to `127.0.0.1` across `docker-compose.yml`, `env.default`, docs, and topology diagrams so unauthenticated test ports bind loopback by default. (#142, #170)
- Hardened `scripts/inject-extra-peers.sh` and `pacs.sh add-peer` via two-pass HostTable symbol collection, reserved-peer collision rejection (`all_peers`, `pacs1`, `pacs2`, `test_client`, `store_scp`), strict field validation (name, 16-char AE, hostname, port 1-65535), and expanded `tests/test-adhoc-peers.sh` (13/13) and `scripts/tests/test_pacs_cli.py`. (#142, #170)
- Restricted `envsubst` in `scripts/entrypoint.sh` to the 11 expected template variables, locked `/tmp/dcmqrscp.cfg` mode to `0600`, and fail-fast on unexpanded `${...}` placeholders. (#170)
- Upgraded `scripts/gen-certs.sh` to X.509 v3 (`CA:TRUE,pathlen:0`, leaf SANs + `serverAuth`/`clientAuth` EKU), separated `tls-certs` and `tls-client-certs` volumes so CA/server private keys never mount into `test-client`, enforced peer authentication via DCMTK `-rc` (`--require-peer-cert`), and expanded `tests/test-tls.sh` to 8 checks covering rogue-CA rejection, C-STORE, C-FIND, and C-GET integrity. (#170)
- Enabled `read_only: true` with `/tmp` tmpfs on all four SCP containers (`pacs-server`, `pacs-server-2`, `storescp-receiver`, `mwl-server`) and constrained `test-client` with `no-new-privileges:true`, `cap_drop: [ALL]`, `cap_add: [DAC_OVERRIDE, CHOWN, FOWNER]`, and host UID/GID ownership restoration. (#170, #172)

## [0.3.0] - 2026-11-17

### Added
- C-GET verification: `tests/test-get.sh` (`./pacs.sh test get`) retrieves the CT, MR and CR fixture studies with `getscu`, requires a final DICOM Success and the exact instance counts (5/6/2), and compares instance UIDs, metadata and full PixelData with the fixture manifests. A success response without delivered files fails. (#107)
- Opt-in lossless compressed transfer syntaxes: `DICOM_TRANSFER_SYNTAX` (`uncompressed`, `jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`) sets the incoming preference, with the uncompressed syntaxes as fallback, and `DICOM_MOVE_TRANSFER_SYNTAX` sets the outgoing C-MOVE preference. Both default to `uncompressed`. DCMTK 3.6.9 does not transcode, so a C-MOVE works only when the stored encoding matches the outgoing preference. (#113)
- `tests/test-concurrent-store.sh` (`./pacs.sh test concurrent-store`) stores in parallel to both PACS servers and verifies the UID, metadata and PixelData of every instance. CI also checks the stored data after a restart, a recreation and an idle SIGKILL. (#115)
- `tests/test-tls-runtime.sh` checks authenticated TLS C-ECHO and C-STORE against a temporary TLS `storescp` in the test client, compares the stored instance and its PixelData, and requires plaintext to be refused. It needs no PACS overlay. (#114)
- `PACS_BIND_ADDR` sets the host interface of the published ports (default `0.0.0.0`, as before). (#87)
- Reference pages `docs/07_dicom_operations.md` to `docs/12_development.md`, and a README lint (`scripts/readme_lint.py`, Documentation Audit workflow) that checks the README against `docs/contributing/README_POLICY.md` and its release link against `VERSION`. (#100)
- Host tests workflow that runs the Python tests in `scripts/tests` on pull requests and pushes to `develop` and `main`. (#116)
- `tests/test-generator-reuse.sh` checks when the data generator reuses or rewrites its output. (#138)
- CI runs the restricted-mode suite, and `tests/test-all.sh` includes the transfer-syntax and load-smoke suites. (#84)

### Changed
- The image is built on `debian:trixie-slim` with DCMTK 3.6.9, pinned by digest (was `debian:bookworm-slim` with DCMTK 3.6.7). The `dcmtk` package accepts Debian `3.6.9-*` revisions by default, `--build-arg DCMTK_PACKAGE_VERSION=...` selects an exact one, and the installed version is written to `/usr/share/doc/dcmtk/package-version.txt`. (#90, #112)
- `dcmqrscp` is rebuilt from the matching Debian source package with `patches/atomic-store-filenames.patch`. The other DCMTK tools are the distribution binaries. (#115)
- The TLS overlay (`docker-compose.tls.yml`) now serves authenticated TLS on the primary PACS. With `TLS_ENABLED=true`, `tests/test-tls.sh` fails on missing TLS support or credentials instead of skipping. Outgoing C-MOVE from the PACS stays cleartext; `movescu` and `wlmscpfs` have no TLS options in this image. (#112)
- `DICOM_PORT` is the internal port of all four SCPs, their healthchecks, the peer templates, the worklist and the test client, in both overlays. The host ports stay separate. (#110)
- `tests/test-load-smoke.sh` requires every store and query to succeed and compares exact SOP Instance UIDs, metadata and PixelData manifests. Aggregate counts alone no longer pass. (#117)
- The README is a short entry page. Its reference sections moved to `docs/07` to `docs/12` with their text kept. (#100)
- The data generator checks only its own `ct/`, `mr/` and `cr/` output. It reuses that output when each folder holds the manifest count of files and the first instance of each modality matches the current settings (SOP Instance UID, PixelData present or absent, Rows and Columns); otherwise it rewrites the files. Other files under `data/` are kept. (#138)
- `pacs-server` has a healthcheck `start_period` of 180s, so the realistic PixelData profile can finish generating before failed checks count. (#138)
- The test client reports healthy only after its fixture generation finishes. (#115)
- Test Isolation reports every check on every pull request: a first job classifies the changed paths, and documentation-only changes skip the Docker steps (#108). A push whose previous commit is not in the fetched history runs every suite (#134). RELEASE.md records the `main` protection and the checks that `develop` and `main` require (#82, #135).

### Fixed
- Concurrent C-STORE associations could choose the same filename and overwrite another instance. Filenames are now reserved atomically. (#115)
- `./pacs.sh test` ignored the documented `LOAD_SMOKE_*` host settings. It now forwards them. (#116)
- `./pacs.sh up`, `reset` and `add-peer` recreated services from `docker-compose.yml` alone, so a TLS stack restarted in cleartext and a restricted stack lost its whitelist. They now keep the compose files the stack was started with. (#136)
- Generated CT files carried RescaleIntercept -1024 on top of stored Hounsfield values, so viewers showed every band 1024 HU too low. The intercept is now 0. Existing `data/ct` output from an earlier version is reused as it is; run `./pacs.sh clean-data` to have it regenerated. (#137)
- The C-FIND tests count matches from the DIMSE responses (#131) and filter by series `Modality`, because `dcmqrscp` ignores `ModalitiesInStudy` (#132). The transfer syntax tests check the negotiated syntax instead of the exit code (#133).
- Restricted mode: the test script no longer dies on an undefined `err`, the overlay healthchecks no longer depend on the AE whitelist, and the whitelisted containers' names match the HostTable. The transfer syntax test no longer uses the nonexistent `+xs` flag. (#84)
- `run_test_expect_fail` runs its command once instead of twice. (#88)
- `gen-certs.sh` regenerates a certificate whose key is missing, `inject-extra-peers.sh` skips out-of-range ports and duplicate names, the service status table aligns in a terminal, and `wait-for-pacs.sh` shows the last `echoscu` error. (#89)
- The README lint no longer reports image dimensions as unsourced speedup claims. (#109)
- Documentation: TLS fail-fast wording in `docs/04` and the entrypoint (#85); fixture table, MWL port 11115 and CLI tables (#86); README statements (#99); TLS and codec statements (#104); the worklist service and a free host port for an additional PACS in the usage guide (#105); `mwl-server` in `./pacs.sh help` (#106); configuration and CLI statements (#140); examples that now run as written (#138).

### Security
- `docs/10_security.md` states that restricted mode covers only the two `dcmqrscp` servers, while `storescp-receiver` and `mwl-server` accept any caller in every mode, and shows how to restrict the published bind address with `PACS_BIND_ADDR`. The production config example lists the self and sibling PACS. (#87)
- The `dcmtk` package follows Debian security revisions of 3.6.9 by default. Before the move to trixie, the bookworm pin was raised to `3.6.7-9~deb12u4` after Debian replaced the pinned revision. (#103, #112)

## [0.2.0] - 2026-05-31

### Added
- `LICENSE` file (MIT) matching the README license claim.
- `VERSION` stamp and this `CHANGELOG.md` so downstream consumers can pin a known release.
- Conformance / Capabilities table in the README documenting supported vs unsupported DICOM services (DICOMweb, MWL, MPPS, Storage Commitment, TLS, compressed transfer syntaxes).
- Per-service memory and CPU limits in `docker-compose.yml`.
- `scripts/fixture-manifest.sh` — a single source of truth for the synthetic fixture identity (OID root, study/series UIDs, instance counts, patient demographics). The data generator and every test script source it, so the suite can be retargeted at an external / non-DCMTK PACS by overriding `OID_ROOT` without editing any assertion. README documents the external-PACS procedure.
- Modality Worklist (MWL) support: a `worklist` role running `wlmscpfs`, a new `mwl-server` service (AE `DCMTK_WLM`, host port 11115), manifest-driven `.wl` worklist items (`scripts/generate-worklist.sh`) that share patient identity with the Q/R data, and `tests/test-worklist.sh` (`findscu -W`) wired into `test-all.sh` and the CI matrix. MPPS and Storage Commitment remain out of scope (DCMTK ships no such SCP).
- Ad-hoc C-MOVE destinations via `EXTRA_PEERS`: `scripts/inject-extra-peers.sh` injects `name=AE:host:port` peers into the rendered HostTable at startup (defined before the `all_peers` reference), so retrieval to an external listener no longer needs a template edit + rebuild. Added `./pacs.sh add-peer <name> <ae> <host> <port>` (sets `EXTRA_PEERS` and restarts the PACS) and `tests/test-adhoc-peers.sh`. End-to-end delivery to an injected destination is covered by `tests/test-adhoc-cmove.sh` and the `test-adhoc-cmove` CI job (C-MOVE to a destination registered only via `EXTRA_PEERS`, with receiver-side arrival verification).
- TLS profile for secure DICOM transport (opt-in, build-dependent): the `docker-compose.tls.yml` overlay switches the primary PACS to authenticated TLS (`dcmqrscp +tls`), with `scripts/gen-certs.sh` generating a self-signed CA + server + client certificates into a shared volume, and `tests/test-tls.sh` asserting a `+tls` C-ECHO succeeds while plaintext is refused. **Caveat:** the stock Debian apt `dcmtk` package is not linked against OpenSSL (observed during development when `+tls` failed with "Unknown option +tls"), so `+tls` is unavailable on the default image. On the default image the entrypoint refuses to start (exit 1) with a clear error when `TLS_ENABLED=true`, rather than deadlocking or silently downgrading to cleartext; `test-tls.sh` skips when TLS is unavailable. The profile is ready for a TLS-capable (source-built / OpenSSL-linked) dcmtk image. `docs/04_work_plan.md` and `docs/05_usage_guide.md` corrected accordingly. (There is intentionally no TLS-serving CI job; a `test-tls-skip` job asserts the skip path instead.)
- `RELEASE.md` documenting the release process (version bump, changelog roll, annotated tag, `develop`→`main` promotion) and the three-tier branch model, so the publish boundary cannot silently drift again. (#67)

### Changed
- Network-facing PACS and receiver services now run as a dedicated non-root user (`pacs`, uid 10001) instead of `root`. The test-client helper (no published ports) stays root so it can write synthetic data into the host-bind-mounted `./data`.
- Synced the README CLI command table and Project Structure tree with the actual `pacs.sh` subcommands and on-disk file layout.

### Fixed
- Aligned the remaining TLS documentation with the build-dependent reality: rewrote the `docs/05_usage_guide.md` TLS section (stock apt dcmtk is not OpenSSL-linked, so `+tls` is unavailable on the default image; it now cross-references `docker-compose.tls.yml` + `scripts/gen-certs.sh` and gates the `+tls` examples), corrected the CHANGELOG "verified in CI" wording (there is no standing TLS-serving CI job), and fixed the README Project Structure counts (5 services / 4 volumes). (#66)
- Standardized shell discipline: `set -euo pipefail` across `entrypoint.sh`, `generate-test-data.sh`, `generate-worklist.sh`, and `wait-for-pacs.sh` (the sourced `fixture-manifest.sh` / `pixel-data-profile.sh` intentionally keep no `set` directive so they do not alter the caller's shell). Renamed the shadowing `TMPDIR` in the data generator to `GEN_TMPDIR`, and stopped suppressing `dump2dcm` stderr so a malformed fixture surfaces a diagnostic. (#65)
- `tests/test-tls.sh` is now exercised in automation: a `test-tls-skip` CI job asserts it skips cleanly (exit 0) on the default cleartext stack, and it is wired into `test-all.sh`, so a regression in its skip guards can no longer go undetected. (#63)
- Ad-hoc C-MOVE delivery to an `EXTRA_PEERS`-injected destination now has a re-runnable in-repo gate: `tests/test-adhoc-cmove.sh` C-MOVEs to a destination registered only via `EXTRA_PEERS` (a fresh AE absent from the static HostTable) and verifies arrival on the receiver, wired into a `test-adhoc-cmove` CI job and into `test-all.sh` (skips when no ad-hoc destination is configured). Replaces the prior out-of-repo "host-verified" note. (#62)
- `scripts/inject-extra-peers.sh` now validates each `EXTRA_PEERS` entry (exactly `name=AE:host:port`, non-empty fields, numeric port) and skips malformed ones with a warning instead of corrupting the rendered config; it also matches an indented `all_peers` line (fixing a silent no-op against the production example) and falls back to `HostTable END` when there is no `all_peers` line. `./pacs.sh add-peer` mirrors the same field validation, and the docstring now describes the real `all_peers` anchor. (#61)
- `tests/test-all.sh` no longer reports "ALL TESTS PASSED" when a suite aborts at the process level (non-zero exit) without emitting `[FAIL]` markers. The aggregator now tracks per-suite exit codes (`SUITES_FAILED`) independently of the parsed `[PASS]`/`[FAIL]` counts, treats a missing suite script as a failure rather than a silent skip, and gates its final verdict on both signals. A new `test-aggregator` CI job runs the aggregator against a fresh stack so its own verdict logic is under test. (#60)
- TLS overlay no longer deadlocks the stack on a non-TLS-capable image. When `TLS_ENABLED=true` but the `dcmqrscp` build lacks `+tls`, the entrypoint now fails fast (`exit 1`) with an explicit error instead of falling through to cleartext while the overlay healthcheck hung on `echoscu +tls` — which previously left `pacs-server` permanently unhealthy and blocked `test-client` from starting (#59).

### Security
- Added `cap_drop: [ALL]` and `security_opt: [no-new-privileges:true]` to the four network-facing services (`pacs-server`, `pacs-server-2`, `storescp-receiver`, `mwl-server`) as defence-in-depth atop the non-root user; the high-port DICOM listeners need no Linux capabilities. A read-only root filesystem is deferred (documented in `docker-compose.yml`) because the entrypoint renders config to `/tmp` and DCMTK tools use temp files. (#64)
- Reduced privilege of the network-facing DICOM services (non-root) and bounded per-container resource usage, lowering blast radius when the stack is wired into a downstream test loop.

## [0.1.0] - 2026-05-30

Initial baseline: DCMTK `dcmqrscp` test PACS exposing C-ECHO / C-STORE / C-FIND / C-MOVE,
a two-PACS topology plus a `storescp` C-MOVE receiver and a test-client SCU container,
deterministic synthetic CT/MR/CR data, an opt-in AE-whitelist restricted profile, and a
scripted DIMSE test suite with receiver-side C-MOVE verification.

[Unreleased]: https://github.com/kcenon/dcmtk-docker/compare/v0.9.0...develop
[0.9.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.8.1...v0.9.0
[0.8.1]: https://github.com/kcenon/dcmtk-docker/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/kcenon/dcmtk-docker/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/kcenon/dcmtk-docker/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/kcenon/dcmtk-docker/releases/tag/v0.2.0
