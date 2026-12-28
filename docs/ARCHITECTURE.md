---
doc_id: "DCM-ARCH-001"
doc_title: "Architecture Documentation - dcmtk-docker"
doc_version: "0.9.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "ARCH"
---

# Architecture Documentation - dcmtk-docker

> **SSOT**: This document is the single source of truth for **Architecture Documentation - dcmtk-docker** (`v0.9.0`).

> **Version:** 0.9.0
> **Last Updated:** 2026-12-28
> **Language:** **English** | [한국어](ARCHITECTURE.kr.md)

---

## Table of Contents

- [Overview](#overview)
- [Multi-Role Image Pattern](#multi-role-image-pattern)
- [5-Service Network and Storage Topology](#5-service-network-and-storage-topology)
- [DIMSE C-MOVE and Protocol Data Flow](#dimse-c-move-and-protocol-data-flow)
- [Security and Compose Overlays](#security-and-compose-overlays)
- [Test Data and CI Verification](#test-data-and-ci-verification)
- [Ecosystem Position](#ecosystem-position)
- [Historical Design Baseline](#historical-design-baseline)

---

## Overview

`dcmtk-docker` provides a containerized, deterministic DICOM network test environment built on `debian:trixie-slim` and DCMTK `3.6.9-*`. It runs five Docker Compose services connected on an isolated bridge network (`dicom-net`) to support DIMSE verification, storage, query/retrieve (C-MOVE and C-GET), Modality Worklist (MWL), lossless compressed transfer syntaxes, and opt-in TLS and AE-whitelist security profiles.

| Component | Baseline (`v0.9.0`) | Source of Truth |
|-----------|---------------------|-----------------|
| Base Image | `debian:trixie-slim` (digest pinned) | [`Dockerfile`](../Dockerfile) |
| DICOM Toolkit | DCMTK `3.6.9-*` (`apt`, security revisions accepted) | [`Dockerfile`](../Dockerfile), [`09_configuration.md`](09_configuration.md) |
| PACS Patch | C++17 `atomic-store-filenames.patch` on `dcmqrscp` | [`patches/build-pacs.sh`](../patches/build-pacs.sh) |
| Runtime Users | Non-root `pacs:pacs` (`10001:10001`) for SCPs; `${HOST_UID:-10001}` (group `10001`) for `test-client` (`10001:10001` in standalone Compose) | [`Dockerfile`](../Dockerfile), [`docker-compose.yml`](../docker-compose.yml), [`docker-compose.standalone.yml`](../docker-compose.standalone.yml) |
| Services | 5 services (`pacs-server`, `pacs-server-2`, `storescp-receiver`, `mwl-server`, `test-client`) | [`docker-compose.yml`](../docker-compose.yml) |
| Network & Volumes | 1 bridge (`dicom-net`), 4 named volumes (`pacs-data`, `pacs2-data`, `received-data`, `worklist-data`) plus `testdata` in standalone Compose | [`docker-compose.yml`](../docker-compose.yml), [`docker-compose.standalone.yml`](../docker-compose.standalone.yml) |
| Overlays | `docker-compose.ghcr.yml`, `docker-compose.tls.yml`, `docker-compose.restricted.yml` | [`05_usage_guide.md`](05_usage_guide.md), [`10_security.md`](10_security.md) |
| License | MIT | [`LICENSE`](../LICENSE) |

---

## Multi-Role Image Pattern

All five Compose services are built from a single multi-stage [`Dockerfile`](../Dockerfile) and specialize at container startup via the `ROLE` environment variable in [`scripts/entrypoint.sh`](../scripts/entrypoint.sh).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/multi-role-image-pattern-dark.svg">
  <img src="assets/diagrams/multi-role-image-pattern.svg" alt="Single hardened Docker image build stages and ROLE-based container dispatch">
</picture>

### Multi-Stage Build Pipeline

1. **`base` stage**: Starts from a digest-pinned `debian:trixie-slim` image, installs `dcmtk=${DCMTK_PACKAGE_VERSION}` (default `3.6.9-*`), `gettext-base` (`envsubst`), `netcat-openbsd` (`nc`), and `openssl`, and records the installed package revision in `/usr/share/doc/dcmtk/package-version.txt`. SCU and codec binaries (`echoscu`, `storescu`, `findscu`, `movescu`, `getscu`, `storescp`, `wlmscpfs`, `dcmcjpeg`, `dcmcjpls`, `dcmcrle`, `dcmdjpeg`, `dcmdjpls`, `dcmdrle`, `dcmconv`, `dcmdump`, `dump2dcm`, `dcmqridx`) remain the distribution binaries.
2. **`pacs-source` and `pacs-build` stages**: Enable `deb-src`, fetch the exact matching Debian `dcmtk` source package and `libdcmtk-dev`, and invoke [`patches/build-pacs.sh`](../patches/build-pacs.sh). That script first runs [`patches/test-filename-reservation.cc`](../patches/test-filename-reservation.cc) against the unpatched distribution library to confirm the upstream race defect (`allocations=128 reserved=0`), applies [`patches/atomic-store-filenames.patch`](../patches/atomic-store-filenames.patch) (`--fuzz=0`, per-PID re-seeding across `fork()`, `EINTR`/`EEXIST` retries, `open(..., O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0640)` in `dcmqrdb/libsrc/dcmqrdbi.cc`), compiles a static C++17 `dcmqrscp` binary with OpenSSL and built-in dictionary support, and passes `filename-reservation-test` (`first_unique=16 mode_ok=128 reserved=128`).
3. **Final image**: Copies the patched `/usr/local/bin/dcmqrscp`, source copyright, patch file, and `VERSION` (`/usr/share/doc/dcmtk/dcmtk-docker-version.txt`), symlinks `/usr/bin/dcmqrscp` to `/usr/local/bin/dcmqrscp`, creates non-root `pacs:pacs` (uid/gid `10001`), copies `config/` and compliance `tests/` (both kept read-only `root:root`) plus runtime `scripts/` (including role-aware `scripts/healthcheck-container.sh` declared in `HEALTHCHECK`), grants `/dicom` ownership to `pacs:pacs`, and sets `USER 10001:10001`.

### Entrypoint Dispatch (`scripts/entrypoint.sh`)

| `ROLE` | Compose Service | Underlying Binary | Startup Behavior |
|--------|-----------------|-------------------|------------------|
| `pacs-server` | `pacs-server`, `pacs-server-2` | `/usr/local/bin/dcmqrscp` | Invokes [`scripts/pacs-storage-recovery.sh`](../scripts/pacs-storage-recovery.sh) (recursive pure-`perl-base` Part 10 sweep across depth-1 and `seed/*/*.dcm`, collision-safe `.corrupt/*.corrupt` quarantine, `PACS_SEED_DAMAGED`-gated `seed/` self-healing with `seed/`-first `dcmqridx` ordering, startup `dcmqridx -p` `index.dat` parity verification and auto-rebuild across both PACS nodes), parses transfer syntax presets (`+xs`/`+xt`/`+xr`/`+xd`, `-xs`/`-xt`/`-xr`/`-xd`), renders `CONFIG_TEMPLATE` via allowlisted `envsubst` (`0600`), injects `EXTRA_PEERS`, seeds `${STORAGE_DIR}/${AE_TITLE}/seed` with an atomic `sig=<sha256>` guard in `.indexed` (respecting 0-byte wipe markers), checks `--enable-tls` when `TLS_ENABLED=true`, and executes `dcmqrscp`. |
| `storescp` | `storescp-receiver` | `storescp` | Parses incoming transfer syntax flags and runs `storescp --output-directory /dicom/received --sort-on-study-uid prefix --filename-extension .dcm`. |
| `worklist` | `mwl-server` | `wlmscpfs` | Runs `scripts/generate-worklist.sh` (producing `.wl` files and mandatory `lockfile` under `/dicom/worklist/${WLM_AE_TITLE}/`) and starts `wlmscpfs -dfp /dicom/worklist --disable-file-reject`. |
| `test-client` | `test-client` | `sleep infinity` | Clears stale readiness flag, runs `scripts/generate-test-data.sh` into host-mounted `./data`, creates `/tmp/dcmtk-test-client.ready`, and stays alive for `docker compose exec` test runs. |
| `custom` | *(one-off `run`)* | `exec "$@"` | Executes arbitrary commands cleanly without starting long-lived daemons (used by `tests/test-tls-runtime.sh` and ad-hoc `dcmdump`). |

---

## 5-Service Network and Storage Topology

All services attach to a single Docker bridge network (`dicom-net`) where every SCP listens internally on `DICOM_PORT` (default `11112`). Host ports are mapped individually (`11112`–`11115`) and bind to `PACS_BIND_ADDR` (default `127.0.0.1`).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5-service Docker network topology, host ports, named volumes, and overlays">
</picture>

### Service Matrix

| Service | AE Title | Host Port | Internal Port | User | Named Volume | Healthcheck |
|---------|----------|-----------|---------------|------|--------------|-------------|
| `pacs-server` | `DCMTK_PACS` | `11112` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `pacs-data:/dicom/db` | `/usr/local/bin/healthcheck-pacs.sh` (`echoscu` permissive / `nc -z` restricted cleartext / `openssl s_client` mTLS with `-verify_return_error` & SAN verification; overlay-order-independent) |
| `pacs-server-2` | `DCMTK_PAC2` | `11113` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `pacs2-data:/dicom/db` | `/usr/local/bin/healthcheck-pacs.sh` (`echoscu` permissive / `nc -z` restricted cleartext / `openssl s_client` mTLS with `-verify_return_error` & SAN verification; overlay-order-independent) |
| `storescp-receiver` | `STORE_SCP` | `11114` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `received-data:/dicom/received` | `echoscu -aet HEALTHCHECK` (`+tls -rc` under TLS overlay) |
| `mwl-server` | `DCMTK_WLM` | `11115` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `worklist-data:/dicom/worklist` | `echoscu -aet HEALTHCHECK` |
| `test-client` | `TEST_SCU` | *(none)* | *(none)* | `${HOST_UID:-10001}` (group `10001`) | `received-data`, `pacs-data:ro`, `pacs2-data:ro` | `test -f /tmp/dcmtk-test-client.ready` |

### Storage and Bind Mounts

- **4 named volumes**: `pacs-data` and `pacs2-data` isolate each PACS database (`index.dat` + stored `.dcm` files); `received-data` stores files delivered by C-MOVE and is also mounted into `test-client` so test scripts verify arrived SOP Instance UIDs, metadata, and PixelData directly on disk; `worklist-data` persists generated MWL `.wl` entries and `lockfile`.
- **Host bind mounts**: `./config:/etc/dcmtk:ro` supplies `dcmqrscp` templates to both PACS servers; `./data:/dicom/testdata` provides template dumps and stores generated synthetic fixtures (`ct/`, `mr/`, `cr/`); `./tests:/tests:ro` exposes test scripts inside `test-client`.
- **`test-client` dependency readiness**: `depends_on` waits for all four SCPs to report `service_healthy`. `pacs-server` uses `start_period: 180s` so realistic PixelData generation can complete on 1 CPU without failing healthchecks.

---

## DIMSE C-MOVE and Protocol Data Flow

Unlike C-GET (which returns instances over the requesting association), DICOM C-MOVE is a two-association operation. The SCP looks up the requested Move Destination AE in its static `HostTable` (plus runtime `EXTRA_PEERS` entries) and initiates an independent outbound C-STORE association to the target AE.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE two-association request and C-STORE sub-operation sequence">
</picture>

### Protocol Capabilities & Constraints

- **C-ECHO / C-STORE / C-FIND / C-MOVE / C-GET**: Implemented by `dcmqrscp` and exercised by `tests/test-{echo,store,find,move,get}.sh`. Note that `dcmqrscp` ignores `ModalitiesInStudy` on `STUDY`-level queries; filter modalities at the `SERIES` level using `Modality`.
- **Modality Worklist (`wlmscpfs`)**: Serves `.wl` items keyed by `WLM_AE_TITLE` (`DCMTK_WLM`) sharing patient identities with `scripts/fixture-manifest.sh`, verified with `findscu -W`.
- **Lossless Transfer Syntaxes**: Incoming preferences are controlled via `DICOM_TRANSFER_SYNTAX` (`uncompressed` default, `jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, `deflated`) and outgoing C-MOVE proposals via `DICOM_MOVE_TRANSFER_SYNTAX`. Because DCMTK 3.6.9 `dcmqrscp` does not transcode PixelData, compressed C-MOVE requires matching incoming/stored and outgoing syntax settings. No JPEG 2000 codec is included.
- **Ad-hoc C-MOVE Peers**: `EXTRA_PEERS="name=AE:host:port ..."` (or `./pacs.sh add-peer`) injects entries via [`scripts/inject-extra-peers.sh`](../scripts/inject-extra-peers.sh) before `all_peers` in `/tmp/dcmqrscp.cfg` as outbound C-MOVE targets by default (`EXTRA_PEERS_ALLOW_INBOUND=false`, `EXTRA_PEERS_STRICT=true` in containers).

---

## Security and Compose Overlays

### Container Hardening

All five services drop all Linux capabilities (`cap_drop: [ALL]`), forbid privilege escalation (`no-new-privileges:true`), mount a `read_only: true` root filesystem with a `/tmp` `tmpfs`, and enforce `mem_limit` (`512m`) and `cpus` (`1.0`). The four SCPs bind unprivileged ports (`DICOM_PORT=11112 > 1024`) as `10001:10001` (`pacs`), while `test-client` runs as `${HOST_UID:-10001}:${HOST_GID:-10001}` with supplementary group `10001` so it can write host-mounted `./data` and clean group-writable `/dicom/received` without root.

### Opt-In Compose Overlays

| Overlay | Purpose | Behavior & Limitations |
|---------|---------|------------------------|
| [`docker-compose.tls.yml`](../docker-compose.tls.yml) | Authenticated incoming DICOM mTLS | Generates X.509 v3 test certs (SAN/KU/EKU) under `flock` via `scripts/gen-certs.sh`, destroys the ephemeral CA private key immediately after signing (never persisted to `tls-certs` or `tls-client-certs`), isolates `0600` `server-key.pem` in `tls-certs`, and mounts only `tls-client-certs` (`ca-cert.pem` + `0640` client keypair) into `test-client`; regenerates automatically on expiry, legacy `ca-key.pem`, or `TLS_SERVER_SAN` changes; neither overlay overrides `healthcheck:`, so `scripts/healthcheck-pacs.sh` probes PACS mTLS with `-verify_return_error` + SAN `-verify_hostname`/`-verify_ip` and lets `docker-compose.restricted.yml` and `docker-compose.tls.yml` stack in either `-f` order while preserving `pacs-server`'s `180s` `start_period`; starts `pacs-server`, `pacs-server-2`, and `storescp-receiver` with `+tls`, `+cf`, and `-rc` (fails fast if `--enable-tls` or `--require-peer-cert` is absent). Outgoing C-MOVE sub-associations, `movescu`, and `wlmscpfs` remain cleartext in DCMTK 3.6.9. |
| [`docker-compose.restricted.yml`](../docker-compose.restricted.yml) | Calling AE whitelist enforcement | Switches both PACS servers to `*-restricted.cfg.template` (`Peers = all_peers`) and pins `container_name` so Docker DNS reverse-PTR matches HostTable hostnames without overriding `healthcheck:` (relying on `scripts/healthcheck-pacs.sh` in `docker-compose.yml` so combined overlays preserve mTLS checks and `180s` `start_period`). `storescp-receiver` and `mwl-server` remain open in all modes. |

While containers exist, [`pacs.sh`](../pacs.sh) inspects `com.docker.compose.project.config_files` labels (`resolve_stack_compose_files` in `strict` mode for `up`, `reset`, and `add-peer`, and `soft` mode for `down` and `clean`) so active overlays stay intact without deadlocking teardown.

---

## Test Data and CI Verification

- **Single Source of Truth**: [`scripts/fixture-manifest.sh`](../scripts/fixture-manifest.sh) defines `OID_ROOT`, patient demographics, study/series UIDs, and counts (CT 5, MR 6, CR 2 = 13 instances) for both synthetic DICOM files (`scripts/generate-test-data.sh`, using `perl` `pack()` buffers) and MWL `.wl` files (`scripts/generate-worklist.sh`).
- **Synthetic PixelData**: [`scripts/pixel-data-profile.sh`](../scripts/pixel-data-profile.sh) defines `conservative` (CT 128x128, MR 128x128, CR 224x224) and `realistic` (CT 512x512, MR 256x256, CR 1024x1024) profiles. The generator inspects only `ct/`, `mr/`, and `cr/` to reuse matching fixtures or rewrite automatically when settings change.
- **CI Architecture**:
  - [`host-tests.yml`](../.github/workflows/host-tests.yml): Runs Python unit tests in `scripts/tests/` (`test_ci_runtime_changes.py`, `test_entrypoint_recovery.py`, `test_governance_docs.py`, `test_healthcheck_pacs.py`, `test_pacs_cli.py`, `test_pacs_compose_files.py`, `test_readme_lint.py`, `test_wait_for_pacs.py`).
  - [`static-analysis.yml`](../.github/workflows/static-analysis.yml): Runs `shellcheck` (including `.github/actions/*/action.yml` composite actions), `hadolint`, and SHA256-verified `actionlint`.
  - [`doc-audit.yml`](../.github/workflows/doc-audit.yml): Validates `README.md` and `README.kr.md` against `docs/contributing/README_POLICY.md` and repository diagrams using hash-pinned Python dependencies (`--require-hashes --no-deps`) and 40-char SHA-pinned actions.
  - [`test-isolation.yml`](../.github/workflows/test-isolation.yml): Builds a shared CI image once (gated by `.github/actions/verify-image-hygiene` with `dpkg-manifest-<arch>.txt`, Trivy `CRITICAL,HIGH` CVE scan, and SPDX SBOM) and uses `scripts/ci_runtime_changes.py` to classify changed paths and run 25 isolated Docker jobs across `amd64` and native `arm64` (`test-arm64-smoke` on `ubuntu-24.04-arm` with native `arm64` Trivy CVE gating and `image-security-evidence-arm64`), including non-default port `12012`, concurrent/aborted/`pacs-server-2`/truncated-`index.dat`/recursive-`seed/` storage recovery, conservative + realistic PixelData with `PIXEL_RANGE_CHECK=true` and C-GET integrity, standalone TLS + combined `restricted + tls` overlays (including reversed `tls + restricted` order, restricted `./pacs.sh echo`, and mTLS `protocol-coverage` in `test-tls-serving`), all 4 lossless compressed syntaxes (`jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, `deflated`), negative/positive restricted mode, ad-hoc C-MOVE, `scripts/test-negative-verdicts.sh`, and live `pacs.sh` CLI checks.
  - [`security-scan.yml`](../.github/workflows/security-scan.yml): Runs on `push` to `main`, weekly schedule, and manual dispatch for native `amd64` + `arm64` `.github/actions/verify-image-hygiene` checks with `dpkg-manifest-<arch>.txt` capture, Trivy `CRITICAL,HIGH` scans (visibility + fixable gates), SPDX SBOM artifacts, and severity-filtered (`limit-severities-for-sarif: true`) SARIF upload to GitHub Code Scanning.
  - [`release-image.yml`](../.github/workflows/release-image.yml): On `v*` tags, runs `verify-tag` (`VERSION`/`CHANGELOG.md`/`origin/main` ancestry preflight) followed by native `amd64` + `arm64` single-build scan-then-push with `.github/actions/verify-image-hygiene`, `dpkg-manifest-<arch>.txt` capture, Trivy `CRITICAL,HIGH` gates + severity-filtered Code Scanning SARIF upload (`trivy-dcmtk-docker-<arch>`), SPDX SBOM artifacts (`release-evidence-<arch>`), multi-arch OCI manifest index publishing, and signed SLSA build-provenance + SPDX SBOM attestations (`actions/attest`) on GHCR.

---

## Ecosystem Position

`dcmtk-docker` occupies the Supporting Infrastructure (`Infra`) tier in the 14-repository kcenon ecosystem with zero kcenon C++ dependencies. It acts as an external DCMTK interoperability peer for `pacs_system`, `pacs_bridge`, and `dicom_viewer`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/ecosystem-self-dark.svg">
  <img src="assets/diagrams/ecosystem-self.svg" alt="kcenon 14-repository ecosystem topology highlighting dcmtk-docker">
</picture>

See [`ECOSYSTEM.md`](ECOSYSTEM.md) for the complete 14-repository table and ecosystem cross-references.

---

## Historical Design Baseline

Early `0.1.0` research and design notes (`debian:bookworm-slim`, DCMTK `3.6.7`, initial 4-container draft) are archived in [`docs/archive/`](archive/):

- [DCMTK & DICOM Protocol Research](archive/01_research_dcmtk_dicom.md)
- [Docker Approaches Research](archive/02_research_docker_approaches.md)
- [System Architecture Design (0.1.0)](archive/03_architecture_design.md)
- [Implementation Work Plan (0.1.0)](archive/04_work_plan.md)
