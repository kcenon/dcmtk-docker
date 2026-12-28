# DCMTK PACS Test Environment

**Status: active** | **Latest release:** [v0.9.0](https://github.com/kcenon/dcmtk-docker/releases/tag/v0.9.0) ([changelog](CHANGELOG.md))

**Language:** **English** | [한국어](README.kr.md)

[![Test Isolation](https://github.com/kcenon/dcmtk-docker/actions/workflows/test-isolation.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/test-isolation.yml)
[![Host tests](https://github.com/kcenon/dcmtk-docker/actions/workflows/host-tests.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/host-tests.yml)
[![Static Analysis](https://github.com/kcenon/dcmtk-docker/actions/workflows/static-analysis.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/static-analysis.yml)
[![Documentation Audit](https://github.com/kcenon/dcmtk-docker/actions/workflows/doc-audit.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/doc-audit.yml)

## Overview

A Docker-based PACS integration test environment using DCMTK.
`./pacs.sh up` starts two query/retrieve PACS servers, a C-STORE receiver, a
Modality Worklist server, and a client container with the DCMTK command-line
tools on one Docker network.

## Quick Start

Choose one of three container consumption paths (signed multi-arch `linux/amd64` and `linux/arm64` images are published to `ghcr.io/kcenon/dcmtk-docker`):

**1. Single-container PACS (`docker run`, hardened):**
```bash
docker run -d --name dcmtk-pacs \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/db \
  -p 127.0.0.1:11112:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0
```

**2. Standalone 5-service Compose file (no repository clone):**
```bash
curl -fsSLO https://github.com/kcenon/dcmtk-docker/releases/download/v0.9.0/docker-compose.standalone.yml
docker compose -f docker-compose.standalone.yml up -d --wait
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-echo.sh
```

**3. Repository checkout (prebuilt GHCR image or local source build):**
```bash
# Start all services from GHCR without compiling locally (or `./pacs.sh up` to build from source)
./pacs.sh up --ghcr

# Run the full test suite
./pacs.sh test

# Check service status
./pacs.sh status
```

`./pacs.sh test` runs `tests/test-all.sh`: the C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET,
Modality Worklist, ad-hoc peer, transfer-syntax, load-smoke, and
protocol-coverage suites. The PixelData, ad-hoc C-MOVE delivery, and TLS suites
skip unless their settings are enabled.

> **Note:** `.env` is optional. `docker-compose.yml` uses
> `${VAR:-default}` interpolation, so every variable has a built-in fallback
> even when `.env` is absent. `env.default` is a template that `./pacs.sh up`
> copies to `.env` for customization; it is not read by Docker Compose
> directly. Copy it to `.env` only if you need custom values:
> `cp env.default .env`

## Requirements

- Docker Engine 20.10+ with Docker Compose V2
- Ports 11112-11115 available on the host (configurable via `.env`)

## Architecture

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/diagrams/docker-network-topology-dark.svg">
  <img src="docs/assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5-service Docker network and storage topology">
</picture>

See [Architecture Documentation](docs/ARCHITECTURE.md) ([한국어](docs/ARCHITECTURE.kr.md)) for the multi-role image dispatch, DIMSE C-MOVE sequence, and overlay internals.

## Services

| Service | AE Title | Host Port | Role | Process |
|---------|----------|-----------|------|---------|
| pacs-server | `DCMTK_PACS` | 11112 | Primary PACS (C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET) | `dcmqrscp` |
| pacs-server-2 | `DCMTK_PAC2` | 11113 | Secondary PACS for multi-PACS testing | `dcmqrscp` |
| storescp-receiver | `STORE_SCP` | 11114 | C-MOVE destination / standalone receiver | `storescp` |
| mwl-server | `DCMTK_WLM` | 11115 | Modality Worklist SCP (`findscu -W`) | `wlmscpfs` |
| test-client | `TEST_SCU` | — | Interactive SCU tool container | `sleep infinity` |

All five services build from the same [`Dockerfile`](Dockerfile): `debian:trixie-slim`
with DCMTK 3.6.9 from Debian. The base digest is pinned; Debian security
revisions of 3.6.9 are accepted (see [build policy](docs/09_configuration.md#image-and-package-version-policy)). The PACS
executable is rebuilt from the matching Debian source with an
[atomic storage filename reservation patch](patches/atomic-store-filenames.patch)
for concurrent C-STORE; SCU and codec tools remain the packaged binaries.
The `ROLE` environment variable selects which service to run.

## Capabilities

This is a **classic-DIMSE test PACS** built on DCMTK `dcmqrscp`. It is purpose-built
for deterministic, isolated testing of DICOM network (DIMSE) clients. It supports
uncompressed data by default and opt-in lossless compressed transfer syntaxes.

| Capability | Status | Notes |
|------------|:------:|-------|
| C-ECHO (Verification) | ✅ | Used as the DICOM-native healthcheck |
| C-STORE (Storage) | ✅ | Indexed into a real queryable `index.dat` archive |
| C-FIND (Query) | ✅ | Patient Root + Study Root (`PATIENT`/`STUDY`/`SERIES`/`IMAGE`), wildcards (`*`, `?`), date ranges |
| C-MOVE (Retrieve) | ✅ | Cross-node (`STUDY`/`SERIES`/`IMAGE`) and unknown-destination refusal; destination AE must be in the HostTable |
| C-GET (Retrieve) | ✅ | `getscu` retrieves CT/MR/CR studies plus `SERIES`, `IMAGE`, and empty queries; compares counts, SOP UIDs, metadata and full PixelData |
| IOD & protocol coverage | ✅ | Covers RGB SC, Multi-frame US, Basic Text SR, Encapsulated PDF, `ISO_IR 192` UTF-8 query & retrieval, private tags, `4096`B PDU, `List-of-UID` / `DA` / `TM` ranges, `C-FIND-CANCEL`, TS/SOP/level rejections, overwrite, `-P` C-GET, `12`-assoc burst, storage quota limits, and mTLS execution |
| Uncompressed transfer syntaxes | ✅ | Implicit VR LE, Explicit VR LE, Explicit VR BE |
| AE-title access control | ✅ | Opt-in restricted (whitelist) profile |
| Non-root & read-only containers | ✅ | All five services (`pacs-server`, `pacs-server-2`, `storescp-receiver`, `mwl-server`, `test-client`) run non-root (`HOST_UID`/`HOST_GID` on `test-client`), drop `ALL` capabilities, and mount `read_only: true` (`/tmp` tmpfs) |
| Lossless compressed transfer syntaxes | ✅ | Opt-in `DICOM_TRANSFER_SYNTAX` presets for JPEG Lossless, JPEG-LS Lossless, RLE, and Deflated Explicit VR LE; CI verifies negotiated C-STORE, compressed C-MOVE and decoded PixelData. No JPEG 2000 codec |
| DICOMweb (WADO-RS / QIDO-RS / STOW-RS) | ❌ | Not a DCMTK feature |
| Modality Worklist (MWL) | ✅ | Served by `wlmscpfs` (`mwl-server`); query with `findscu -W` |
| MPPS | ❌ | DCMTK ships no MPPS SCP — use Orthanc / dcm4chee |
| Storage Commitment | ❌ | DCMTK ships no Storage-Commitment SCP — use dcm4chee |
| TLS / secure transport | ✅ | The TLS overlay enforces mTLS (`+tls` / `+cf` / `-rc`) with X.509 v3 SAN/EKU and key separation across `pacs-server`, `pacs-server-2`, and `storescp-receiver`; CI verifies secure associations and plaintext/rogue-CA rejection |

For DICOMweb or MPPS / Storage-Commitment workflows,
reach for [Orthanc](https://www.orthanc-server.com/) or
[dcm4chee-arc-light](https://github.com/dcm4che/dcm4chee-arc-light).

## CLI Wrapper (`pacs.sh`)

A unified CLI script wraps all common operations:

| Command | Action |
|---------|--------|
| `./pacs.sh up [--ghcr \| --pull \| --build]` | Auto-setup `.env`, start all services (`--ghcr` uses GHCR image, `--pull` refreshes tag, default builds locally), wait for health |
| `./pacs.sh down` | Stop all services |
| `./pacs.sh status` | Show service health, ports, and AE titles |
| `./pacs.sh test [suite]` | Run tests (`all`, `echo`, `store`, `find`, `move`, `get`, `pixeldata`, `transfer-syntax`, `load-smoke`, `concurrent-store`, `worklist`, `adhoc-peers`, `adhoc-cmove`, `protocol-coverage`, `tls`) |
| `./pacs.sh add-peer <name> <ae> <host> <port>` | Register an ad-hoc C-MOVE destination and restart the PACS |
| `./pacs.sh logs [service]` | Tail logs (all or specific service) |
| `./pacs.sh shell` | Interactive bash into test-client container |
| `./pacs.sh reset` | Wipe volumes and restart fresh |
| `./pacs.sh clean` | Remove all containers, images, and volumes |
| `./pacs.sh clean-data [--dry-run]` | Remove host-side generated DICOM data (preserves `data/dicom-templates` fixtures) |
| `./pacs.sh echo [host] [port] [called-ae] [calling-ae]` | Quick C-ECHO connectivity check |
| `./pacs.sh version` | Show the dcmtk-docker version |
| `./pacs.sh help` | Show usage with examples |

> The `restricted-mode` suite is run via a compose overlay, not `pacs.sh test`; see [Restricted AE whitelist profile](docs/10_security.md#restricted-ae-whitelist-profile-opt-in).

All `docker compose` commands still work directly if you prefer.

## Configuration

Copy `env.default` to `.env` and edit it to change host ports, AE titles,
resource limits, or ad-hoc C-MOVE peers.
[docs/09_configuration.md](docs/09_configuration.md) lists every variable with
its default and describes the `dcmqrscp` configuration templates.

## Security

The default configuration is for isolated test networks only and is **not safe
for production use**:

- Both PACS servers accept associations from any Calling AE Title (`ANY` Peers).
- Published ports default to loopback (`127.0.0.1` via `PACS_BIND_ADDR`).
  Setting `PACS_BIND_ADDR=0.0.0.0` exposes published ports on all interfaces
  and bypasses host firewalls such as `ufw`.
- The opt-in restricted profile (`docker-compose.restricted.yml`) limits Calling
  AE Titles for the two PACS servers only; `storescp-receiver` and `mwl-server`
  accept any caller in every mode.

[docs/10_security.md](docs/10_security.md) covers the peer whitelist example,
hardening, the bind address, and the restricted profile.

## Documentation

| Page | Contents |
|------|----------|
| [Documentation index](docs/README.md) | SSOT registry of all active documents (`DCM-*`) |
| [Architecture](docs/ARCHITECTURE.md) | Multi-role image, 5-service topology, DIMSE flows, overlays ([한국어](docs/ARCHITECTURE.kr.md)) |
| [Usage guide](docs/05_usage_guide.md) | Setup, CLI reference, operation examples, and troubleshooting ([한국어](docs/05_usage_guide.kr.md)) |
| [PACS integration testing](docs/13_pacs_integration_testing.md) | External SUT topologies, C-MOVE callbacks, mTLS/restricted client setup, and CI patterns ([한국어](docs/13_pacs_integration_testing.kr.md)) |
| [DICOM operations](docs/07_dicom_operations.md) | Start and stop; C-ECHO, C-STORE, C-FIND, and C-MOVE examples; external applications |
| [Test suite and test data](docs/08_test_suite.md) | Suites, transfer syntaxes, load smoke, fixtures, synthetic PixelData |
| [Configuration](docs/09_configuration.md) | Environment variables and defaults; `dcmqrscp` templates |
| [Security notes](docs/10_security.md) | `ANY` peers, peer whitelist, hardening, bind address, restricted profile |
| [Troubleshooting](docs/11_troubleshooting.md) | Rejected associations, C-MOVE destinations, transfer syntaxes, missing data |
| [Project structure and development](docs/12_development.md) | Repository layout, rebuilds, the `custom` role, inspecting DICOM files |
| [dcmqridx behavior](docs/06_dcmqridx_behavior.md) | When the PACS indexes its test data |
| [README policy](docs/contributing/README_POLICY.md) | Rules that `scripts/readme_lint.py` enforces for READMEs |
| [Ecosystem integration](docs/ECOSYSTEM.md) | Role in the 14-repository kcenon ecosystem and peer repositories |

Archived early `0.1.0` design documents: [DCMTK and DICOM research](docs/archive/01_research_dcmtk_dicom.md),
[Docker approaches](docs/archive/02_research_docker_approaches.md),
[architecture design](docs/archive/03_architecture_design.md), and
[work plan](docs/archive/04_work_plan.md). Where they differ, this README, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and the active pages above apply.

## Ecosystem Integration

`dcmtk-docker` serves as the standalone DICOM PACS integration test peer for [pacs_system](https://github.com/kcenon/pacs_system), [pacs_bridge](https://github.com/kcenon/pacs_bridge), and [dicom_viewer](https://github.com/kcenon/dicom_viewer) in the kcenon ecosystem.
See [docs/ECOSYSTEM.md](docs/ECOSYSTEM.md) and [kcenon Ecosystem Overview](https://github.com/kcenon/common_system/blob/main/docs/ECOSYSTEM_OVERVIEW.md) for details.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/diagrams/ecosystem-self-dark.svg">
  <img src="docs/assets/diagrams/ecosystem-self.svg" alt="kcenon 14-repository ecosystem topology highlighting dcmtk-docker">
</picture>

## License

Released under the MIT License. See [LICENSE](LICENSE) for the full text.
