---
doc_id: "DCM-GUID-001"
doc_title: "Usage Guide"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# Usage Guide

> Detailed usage guide for the DCMTK PACS Docker test environment.
> For a quick overview, see the project [README.md](../README.md).

> **Language:** **English** | [한국어](05_usage_guide.kr.md)

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Getting Started](#2-getting-started)
3. [Service Management](#3-service-management)
4. [DICOM Operations](#4-dicom-operations)
5. [Working with Test Data](#5-working-with-test-data)
6. [Configuration Reference](#6-configuration-reference)
7. [Advanced Scenarios](#7-advanced-scenarios)
8. [Troubleshooting Guide](#8-troubleshooting-guide)
9. [Common Test Scenarios](#9-common-test-scenarios)

---

## 1. Prerequisites

| Requirement | Minimum Version | Check Command |
|-------------|----------------|---------------|
| Docker Engine | 20.10+ | `docker --version` |
| Docker Compose | V2 (built-in) | `docker compose version` |
| Disk space | ~200 MB | — |
| Available host ports | 11112-11115 (defaults) | `lsof -iTCP:11112-11115 -sTCP:LISTEN` |

Optional (for host-side DICOM operations):
- DCMTK tools installed locally: `apt install dcmtk` / `brew install dcmtk`

---

## 2. Getting Started

### Container Consumption Modes

Signed multi-arch (`linux/amd64`, `linux/arm64`) images are published to
`ghcr.io/kcenon/dcmtk-docker` with baked `/etc/dcmtk` templates, baked `/tests`
compliance suites, and a role-aware `HEALTHCHECK` (`/usr/local/bin/healthcheck-container.sh`).

#### Tier 1: Single-Container Hardened `docker run`

Start a single hardened DICOM SCP without Docker Compose (mount `-v /dicom/db`
alongside `--read-only` so the non-root `10001:10001` process can write seed
studies and `index.dat`):

```bash
# Primary PACS (default ROLE=pacs-server)
docker run -d --name dcmtk-pacs \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/db \
  -p 127.0.0.1:11112:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0

# Standalone Store SCP receiver (ROLE=storescp)
docker run -d --name dcmtk-storescp \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/received \
  -e ROLE=storescp -e AE_TITLE=STORE_SCP -e STORAGE_DIR=/dicom/received \
  -p 127.0.0.1:11114:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0

# Standalone Modality Worklist SCP (ROLE=worklist)
docker run -d --name dcmtk-wlm \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/worklist \
  -e ROLE=worklist -e AE_TITLE=DCMTK_WLM \
  -p 127.0.0.1:11115:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0
```

#### Tier 2: Standalone 5-Service Compose (No Repository Clone)

Download the release-attached `docker-compose.standalone.yml` (uses baked
`/etc/dcmtk` and `/tests` plus a named `testdata:/dicom/testdata` volume):

```bash
curl -fsSLO https://github.com/kcenon/dcmtk-docker/releases/download/v0.9.0/docker-compose.standalone.yml
docker compose -f docker-compose.standalone.yml up -d --wait

# Run baked-in suites against the pre-seeded archive directly
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-echo.sh
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-find.sh
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-get.sh
```

> **Note:** On a fresh stack, `pacs-server` pre-indexes 3 studies (13 instances).
> Suites that query or retrieve (`test-echo.sh`, `test-find.sh`, `test-move.sh`,
> `test-get.sh`, `test-worklist.sh`, `test-protocol-coverage.sh`) run directly;
> `test-store.sh` and `test-all.sh` expect empty PACS storage (which `./pacs.sh test`
> arranges automatically, or wipe `/dicom/db` with a 0-byte `.indexed` marker first).

#### Supply-Chain Attestation Verification

Verify SLSA build provenance and per-architecture SPDX SBOM attestations before
deploying a pinned tag or digest:

```bash
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker:v0.9.0 --owner kcenon
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker@<arch-digest> \
  --owner kcenon --predicate-type https://spdx.dev/Document
```

### Tier 3: Repository Checkout (`pacs.sh`)

```bash
# Clone the project and enter its folder
git clone https://github.com/kcenon/dcmtk-docker.git
cd dcmtk-docker

# Fast startup using the prebuilt multi-arch GHCR image (no local C++ build)
./pacs.sh up --ghcr

# Or build locally from Dockerfile (required when modifying Dockerfile or patches/)
./pacs.sh up
```

The `up` command automatically:
1. Copies `env.default` to `.env` if `.env` doesn't exist
2. Builds the Docker image and starts all five services
3. Waits for health checks to pass
4. Displays a status table showing service health, ports, and AE titles

> **Note:** Even without running `./pacs.sh up`, `docker compose` commands work
> directly. `docker-compose.yml` does **not** use an `env_file` directive;
> instead, every variable is referenced as `${VAR:-default}`, so the in-file
> default takes effect when neither the shell environment nor a `.env` file
> defines it. `env.default` is a template that `./pacs.sh up` copies to `.env`
> for customization — it is not consumed by Docker Compose directly. The
> defaults baked into `docker-compose.yml` mirror the values in `env.default`.

### Verify the Environment

```bash
# Check service status
./pacs.sh status

# Expected output:
# SERVICE              STATUS       AE TITLE       PORT
# pacs-server          healthy      DCMTK_PACS     11112
# pacs-server-2        healthy      DCMTK_PAC2     11113
# storescp-receiver    healthy      STORE_SCP      11114
# mwl-server           healthy      DCMTK_WLM      11115
# test-client          healthy      TEST_SCU       -

# Run the full test suite
./pacs.sh test
```

### What Happens on Startup

1. Docker builds a single image from `Dockerfile` (debian:trixie-slim + DCMTK 3.6.9 + patched `dcmqrscp`)
2. Five containers start using the service roles:
   - `pacs-server`: runs `pacs-storage-recovery.sh` (recursive Part 10 sweep and `index.dat` reconciliation), renders `dcmqrscp-primary.cfg.template`, seeds `/dicom/db/${AE_TITLE}/seed` (atomic `.indexed` `sig=<sha256>`) → starts `dcmqrscp`
   - `pacs-server-2`: runs `pacs-storage-recovery.sh`, renders `dcmqrscp-secondary.cfg.template` → starts `dcmqrscp`
   - `storescp-receiver`: starts `storescp` with output directory
   - `mwl-server`: generates worklist items (`.wl`, `lockfile`, atomic `.worklist.sig`) → starts `wlmscpfs`
   - `test-client`: generates test data → reports ready → runs `sleep infinity`
3. PACS health checks run `/usr/local/bin/healthcheck-pacs.sh`, adapting automatically across permissive C-ECHO (`echoscu`), restricted cleartext (`nc -z`), and mTLS (`openssl s_client -verify_return_error` with SAN verification), while `storescp-receiver` and `mwl-server` probe via C-ECHO
4. `test-client` waits for both PACS servers, the receiver, and the worklist server
   to be healthy before starting. Its own health check succeeds only after test
   data generation finishes, so `docker compose up --wait` waits for complete
   fixtures as well as ready DICOM services.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/multi-role-image-pattern-dark.svg">
  <img src="assets/diagrams/multi-role-image-pattern.svg" alt="Single hardened image and ROLE-based container dispatch">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="5-service Docker network and storage topology on dicom-net">
</picture>

---

## 3. Service Management

### CLI Wrapper (`pacs.sh`)

The `pacs.sh` script wraps all common operations into short subcommands:

| Command | Action |
|---------|--------|
| `./pacs.sh up [--ghcr \| --pull \| --build]` | Auto-setup `.env`, start all services (`--ghcr` uses `docker-compose.ghcr.yml` with `--no-build`, `--pull` forces pull, `--build` forces local build), wait for health |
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

All `docker compose` commands still work directly if preferred.

### Overlays and `pacs.sh`

`pacs.sh` passes no `-f` to `docker compose`, so Compose takes the file list
from `COMPOSE_FILE` in the environment or `.env`, or else uses
`docker-compose.yml`. To start an overlay through `pacs.sh`, name it in
`COMPOSE_FILE`:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.tls.yml ./pacs.sh up
```

Compose separates the files with `:`. The Windows `docker`, which Git Bash
runs, uses `;` instead, so quote the value there:
`COMPOSE_FILE='docker-compose.yml;docker-compose.tls.yml' ./pacs.sh up`.

While containers of the stack exist, `up`, `reset` and `add-peer` require
consistent compose files (`strict` lookup of `com.docker.compose.project.config_files`
labels, ahead of `COMPOSE_FILE`) and stop if containers were started with
different files or a missing overlay; run `./pacs.sh down` first to switch
overlays. `./pacs.sh down` and `./pacs.sh clean` preserve matching overlays
with a `soft` fallback so inconsistent labels never block teardown.

### Starting Services

```bash
# Start all services (recommended)
./pacs.sh up

# Or use docker compose directly
docker compose up -d

# Start specific services
docker compose up -d pacs-server test-client

# Start with fresh build
docker compose up -d --build
```

### Stopping Services

```bash
# Stop all services (volumes preserved)
./pacs.sh down

# Stop and remove all data volumes
docker compose down -v

# Stop a specific service
docker compose stop pacs-server-2
```

### Viewing Logs

```bash
# All services (follow mode)
./pacs.sh logs

# Specific service
./pacs.sh logs pacs-server

# Last 50 lines
docker compose logs --tail 50 pacs-server
```

### Service Health

```bash
# Status table with health, ports, and AE titles
./pacs.sh status

# Manual health checks (defaults to PACS_BIND_ADDR + PACS1_HOST_PORT from .env;
# 11115 maps to mwl-server)
./pacs.sh echo
./pacs.sh echo localhost 11115
```

### Restarting Services

```bash
# Fresh restart (wipe volumes and rebuild)
./pacs.sh reset

# Restart a single service
docker compose restart pacs-server

# Force recreate (applies config changes)
docker compose up -d --force-recreate
```

---

## 4. DICOM Operations

All commands below are run from the test-client container unless stated otherwise.
Prefix commands with `docker compose exec test-client` when running from the host.

### 4.1 C-ECHO (Verification / Connectivity Test)

Tests basic DICOM connectivity — the "DICOM ping."

```bash
# Test primary PACS
echoscu -v -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112

# Test secondary PACS
echoscu -v -aet TEST_SCU -aec DCMTK_PAC2 pacs-server-2 11112

# Test store receiver
echoscu -v -aet TEST_SCU -aec STORE_SCP storescp-receiver 11112

# With timeout (useful for scripts)
echoscu -to 5 -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
echo $?  # 0 = success
```

### 4.2 C-STORE (Send / Archive Images)

Sends DICOM files to a PACS for storage.

```bash
# Store a single file
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    pacs-server 11112 /dicom/testdata/ct/ct_pat001_1.dcm

# Store all generated modality directories recursively
# (Target ct/mr/cr directly so non-DICOM files under dicom-templates/ are skipped)
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# Store to secondary PACS
storescu -v -aet TEST_SCU -aec DCMTK_PAC2 \
    +sd +r pacs-server-2 11112 /dicom/testdata/ct/
```

### 4.3 C-FIND (Query)

Searches the PACS database. Specify which attributes to return using `-k` flags.
Empty `-k` values (no `=`) request the attribute in the response.

#### Study-Level Queries

```bash
# Find all studies
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="*" \
    -k PatientID \
    -k StudyDate \
    -k StudyDescription \
    -k StudyInstanceUID \
    -k NumberOfStudyRelatedSeries \
    -k NumberOfStudyRelatedInstances

# Find by patient name (wildcard)
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="DOE*" \
    -k StudyInstanceUID

# Find by patient ID
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientID="PAT001" \
    -k StudyDate \
    -k StudyInstanceUID

# Find by date range
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyDate="20240101-20240331" \
    -k PatientName \
    -k StudyInstanceUID
```

This PACS (`dcmqrscp`) does not support `ModalitiesInStudy`. It ignores the
key as a filter, so a STUDY-level `ModalitiesInStudy` query returns every
study, and it leaves the key out of responses. To filter by modality, query
the SERIES level within a study with `Modality`, as shown below.

#### Series-Level Queries

```bash
# Find series within a known study
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=SERIES \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.2.1" \
    -k SeriesInstanceUID \
    -k Modality \
    -k SeriesNumber \
    -k SeriesDescription

# Find series by modality within a known study
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=SERIES \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.2.1" \
    -k Modality="MR" \
    -k SeriesInstanceUID
```

### 4.4 C-MOVE (Retrieve)

Requests the PACS to send images to a registered destination.
The destination must be listed in the PACS HostTable.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE request and C-STORE sub-operation flow">
</picture>

```bash
# Retrieve a study to storescp-receiver
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem STORE_SCP \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

# Retrieve to secondary PACS
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem DCMTK_PAC2 \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"
```

**C-MOVE parameters explained:**
- `-aet TEST_SCU`: Who is requesting (calling AE)
- `-aec DCMTK_PACS`: Who to ask (called AE — the PACS)
- `-aem STORE_SCP`: Where to send the images (move destination AE)

To register an ad-hoc external C-MOVE destination at runtime without editing
templates, run `./pacs.sh add-peer <name> <ae> <host> <port>` on the host
(updates `EXTRA_PEERS` in `.env` and restarts both PACS servers).

### 4.5 C-GET (Direct Retrieve)

Unlike C-MOVE, C-GET returns matched instances directly over the requesting
DICOM association — no HostTable destination entry or separate `storescp`
listener is required, and `getscu` supports mTLS (`+tls`) under the TLS overlay.

```bash
# Retrieve the CT study directly via Study Root (-S) C-GET
mkdir -p /tmp/cget-out
getscu -v -S -aet TEST_SCU -aec DCMTK_PACS \
    -od /tmp/cget-out pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

ls -la /tmp/cget-out

# Retrieve a patient via Patient Root (-P) C-GET
mkdir -p /tmp/cget-patient
getscu -v -P -aet TEST_SCU -aec DCMTK_PACS \
    -od /tmp/cget-patient pacs-server 11112 \
    -k QueryRetrieveLevel=PATIENT \
    -k PatientID="PAT001"
```

### 4.6 Modality Worklist (MWL Query)

`mwl-server` (`wlmscpfs`, AE: `DCMTK_WLM`, internal port `11112`, host port
`11115`) serves Modality Worklist items sharing patient identities with the
synthetic Q/R fixtures.

```bash
# Universal Modality Worklist query (-W)
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0010,0020" \
    -k "0008,0050" \
    -k "0040,0100[0].0008,0060" \
    -k "0040,0100[0].0040,0001" \
    -k "0040,0100[0].0040,0002"

# Filter by Modality (CT)
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0008,0060=CT"

# Filter by ScheduledProcedureStepStartDate closed range (CT + MR)
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0040,0002=20240101-20240228"

# Filter by PatientName wildcard
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010=DOE*" \
    -k "0040,0100[0].0008,0060"
```

### 4.7 File Inspection

```bash
# Dump all DICOM attributes
dcmdump /dicom/testdata/ct/ct_pat001_1.dcm

# Dump specific attributes
dcmdump +P PatientName +P StudyInstanceUID +P Modality \
    /dicom/testdata/ct/ct_pat001_1.dcm

# Show with value lengths
dcmdump +L /dicom/testdata/ct/ct_pat001_1.dcm
```

---

## 5. Working with Test Data

### Automatically Generated Data

On first startup with `GENERATE_TEST_DATA=true`, the system creates synthetic DICOM files:

| Patient | PatientID | Modality | Study UID | Series | Instances |
|---------|-----------|----------|-----------|--------|-----------|
| DOE^JOHN | PAT001 | CT | `{OID_ROOT}.1.1` | 1 (Axial 5mm) | 5 |
| SMITH^JANE | PAT002 | MR | `{OID_ROOT}.2.1` | 2 (T1, T2 Axial) | 3 + 3 |
| WANG^LEI | PAT003 | CR | `{OID_ROOT}.3.1` | 1 (Chest) | 2 |

Default `OID_ROOT`: `1.2.826.0.1.3680043.8.499`

### Adding Custom DICOM Files

Place DICOM files in a folder of your own under `data/`, for example
`data/custom/`. The test-client sees `data/` at `/dicom/testdata/`. Keep them
out of the generated `ct/`, `mr/` and `cr/` folders, and store only your folder:
`storescu +sd` stops at the first file that is not DICOM, such as the
`data/dicom-templates/*.dump` sources.

```bash
# Copy files to a folder of your own on the host
mkdir -p data/custom
cp /path/to/your/files/*.dcm data/custom/

# Files are immediately available in test-client
docker compose exec test-client ls /dicom/testdata/custom/

# Store them into the PACS
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 /dicom/testdata/custom/
```

### Creating Custom Test Data

Use `dump2dcm` to create DICOM files from text descriptions:

```bash
# Create a dump file
cat > data/my_test.dump << 'EOF'
(0002,0001) OB 00\01
(0002,0002) UI =CTImageStorage
(0002,0003) UI [1.2.3.999.1.1.1]
(0002,0010) UI =LittleEndianExplicit
(0010,0010) PN [CUSTOM^PATIENT]
(0010,0020) LO [CUST001]
(0010,0040) CS [F]
(0008,0020) DA [20260101]
(0008,0030) TM [080000]
(0008,0050) SH [ACC999]
(0008,0060) CS [CT]
(0020,000D) UI [1.2.3.999.1]
(0020,000E) UI [1.2.3.999.1.1]
(0020,0011) IS [1]
(0020,0013) IS [1]
(0008,0016) UI =CTImageStorage
(0008,0018) UI [1.2.3.999.1.1.1]
EOF

# Convert to DICOM
docker compose exec test-client \
    dump2dcm /dicom/testdata/my_test.dump /dicom/testdata/custom.dcm

# Verify
docker compose exec test-client dcmdump /dicom/testdata/custom.dcm
```

### Regenerating Test Data

```bash
# Remove existing generated data
rm -rf data/ct data/mr data/cr

# Restart test-client to regenerate
docker compose restart test-client
```

Only the generated `ct/`, `mr/` and `cr/` folders matter here: your own files
elsewhere under `data/` stay as they are and do not stop the regeneration.
The generator also writes these folders again by itself when the containers
are recreated with another `GENERATE_PIXEL_DATA`, PixelData size or
`OID_ROOT`, for example by `docker compose up -d` after editing `.env`.

---

## 6. Configuration Reference

### Environment Variables

Use the [authoritative environment variable table](09_configuration.md#environment-variables)
for defaults, worklist settings, host bind addresses, resource limits, ad-hoc
peers, transfer syntax presets, and PixelData configuration. Copy `env.default`
to `.env` to customize them; Compose reads `.env` and shell overrides.

### dcmqrscp Configuration Template Syntax

Templates in `config/` use `${VARIABLE}` placeholders processed by `envsubst`.

**HostTable entry format:**
```
symbolic_name = (AETitle, hostname, port)
```

**AETable entry format:**
```
AETitle  StorageDirectory  AccessMode  (MaxStudies, MaxBytesPerStudy)  Peers
```

- `AccessMode`: `R` (read), `W` (write), `RW` (both)
- `Peers`: `ANY` (accept all) or a host group name from HostTable

### Lossless Transfer Syntax Presets

Uncompressed syntaxes are negotiated by default. To opt into one lossless
compressed syntax on incoming associations (`DICOM_TRANSFER_SYNTAX`) and
matching outgoing C-MOVE proposals (`DICOM_MOVE_TRANSFER_SYNTAX`), pick one of
the presets below and recreate the stack with `GENERATE_PIXEL_DATA=true`:

| Preset | Transfer Syntax UID | Incoming / Outgoing Flags |
|--------|---------------------|---------------------------|
| `uncompressed` (default) | Implicit/Explicit VR LE, Explicit VR BE | *(none)* |
| `jpeg-lossless` | `1.2.840.10008.1.2.4.70` | `+xs` / `-xs` |
| `jpeg-ls-lossless` | `1.2.840.10008.1.2.4.80` | `+xt` / `-xt` |
| `rle-lossless` | `1.2.840.10008.1.2.5` | `+xr` / `-xr` |
| `deflated` | `1.2.840.10008.1.2.1.99` | `+xd` / `-xd` |

See [Lossless transfer syntax presets](09_configuration.md#lossless-transfer-syntax-presets)
and [Transfer syntax compatibility](08_test_suite.md#transfer-syntax-compatibility)
for transcoding limits and verification steps.

### Volumes

| Volume | Mount Point | Purpose |
|--------|-------------|---------|
| `pacs-data` | `/dicom/db` (pacs-server) | Primary PACS storage |
| `pacs2-data` | `/dicom/db` (pacs-server-2) | Secondary PACS storage |
| `received-data` | `/dicom/received` (storescp-receiver) | C-MOVE received files |
| `worklist-data` | `/dicom/worklist` (mwl-server) | Generated worklist items |
| `./config` (bind) | `/etc/dcmtk` (PACS servers) | Config templates (read-only) |
| `./data` (bind) | `/dicom/testdata` (test-client) | Test DICOM files |
| `./tests` (bind) | `/tests` (test-client) | Test scripts (read-only) |

---

## 7. Advanced Scenarios

### Multi-PACS Forwarding

Store images in primary PACS, then move them to secondary:

```bash
# 1. Store to primary
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 /dicom/testdata/ct/

# 2. Move from primary to secondary
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem DCMTK_PAC2 \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="DOE*"

# 3. Verify on secondary
findscu -v -S -aet TEST_SCU -aec DCMTK_PAC2 pacs-server-2 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="*" \
    -k StudyInstanceUID
```

### Stress Testing

```bash
# Repeated single-file store
storescu --repeat 100 -aet TEST_SCU -aec DCMTK_PACS \
    pacs-server 11112 /dicom/testdata/ct/ct_pat001_1.dcm

# Parallel stores (from host)
for i in $(seq 1 5); do
    docker compose exec -d test-client \
        storescu -aet "SCU_$i" -aec DCMTK_PACS \
        +sd +r pacs-server 11112 \
        /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr &
done
wait
```

### Using from CI/CD

```yaml
# Example GitHub Actions step
- name: Run PACS integration tests
  run: |
    git clone https://github.com/kcenon/dcmtk-docker.git
    cd dcmtk-docker
    ./pacs.sh up
    ./pacs.sh test
    ./pacs.sh clean
```

Or start the stack with `docker compose` directly (no `.env` copy needed
because every variable in `docker-compose.yml` has a `${VAR:-default}`
fallback). `--wait` returns once every service is healthy, including the
test-client after it has generated its data. Run the suites through
`./pacs.sh test`, not `docker compose exec -T test-client /tests/test-all.sh`:
the primary PACS indexes the synthetic studies when it starts, and the C-STORE
suite needs both PACS nodes empty, which `./pacs.sh test` arranges first.

```yaml
- name: Run PACS integration tests
  run: |
    git clone https://github.com/kcenon/dcmtk-docker.git
    cd dcmtk-docker
    docker compose up -d --build --wait
    ./pacs.sh test
    docker compose down -v
```

### Custom Role

Run any DCMTK command as a one-off container:

```bash
# Run dcmdump on a file
docker compose run --rm -e ROLE=custom test-client \
    dcmdump /dicom/testdata/ct/ct_pat001_1.dcm

# Run a custom script
docker compose run --rm -e ROLE=custom test-client \
    bash -c "echoscu pacs-server 11112 && echo 'PACS is up'"
```

### TLS-Secured DICOM (DICOM TLS)

The image uses Debian trixie's DCMTK 3.6.9 with OpenSSL. The TLS overlay
switches all three TLS-capable SCPs (`pacs-server`, `pacs-server-2`, and
`storescp-receiver`) to authenticated `+tls` (`-rc`), leaving only `mwl-server`
(`wlmscpfs`) cleartext because `wlmscpfs` has no TLS support. Incoming storage,
query, and C-GET associations support TLS. In 3.6.9, outgoing C-MOVE
sub-associations remain cleartext and `movescu` has no TLS options.

`scripts/gen-certs.sh` (synchronized via `flock`) generates an ephemeral X.509 v3
test CA (whose `ca-key.pem` is created in a `0700` temporary directory and
destroyed immediately after signing, never persisted to runtime volumes) plus
server and client certificates (with SAN, BasicConstraints, and Server/Client
EKU). The `0600` `server-key.pem` stays inside the server-only
`tls-certs` volume while `test-client` mounts only `tls-client-certs`
(`ca-cert.pem` and the `0640` client keypair), and `gen-certs.sh` regenerates
automatically if near expiry, if legacy `ca-key.pem` exists, or if
`TLS_SERVER_SAN` changes. These are test credentials, not production
certificates. `tests/test-tls.sh` checks key isolation, X.509 v3 SAN/EKU,
authenticated mTLS (`+tls -rc`) C-ECHO/C-STORE/C-FIND/C-GET on `pacs-server`,
mTLS + plaintext/rogue-CA rejection on `pacs-server-2` and `storescp-receiver`,
and PixelData manifest integrity. It skips only when TLS is disabled; missing
TLS tools or certificates under the overlay fail the test.

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build --wait
docker compose -f docker-compose.yml -f docker-compose.tls.yml \
    exec test-client /tests/test-tls.sh

# Combine Calling-AE whitelist enforcement with mTLS cleanly (in either -f order):
docker compose -f docker-compose.yml -f docker-compose.restricted.yml -f docker-compose.tls.yml \
    up -d --build --wait
```

When `TLS_ENABLED=true`, the entrypoint checks `dcmqrscp --help` for
`--enable-tls` and refuses to start if TLS support is missing. It never
falls back to plaintext. PACS healthchecks run
`/usr/local/bin/healthcheck-pacs.sh`, which adapts automatically across
permissive (`echoscu`), restricted cleartext (`nc -z`), and mTLS
(`openssl s_client -verify_return_error` with `-verify_hostname localhost` /
`-verify_ip 127.0.0.1`) modes while preserving `start_period: 180s` on
`pacs-server` — avoiding `HEALTHCHECK` Calling-AE conflicts and overlay-order
regressions when stacked with `docker-compose.restricted.yml`. Similarly,
`./pacs.sh echo` automatically routes primary and secondary PACS checks
through `test-client` when the restricted overlay is active (even if host
`echoscu` is installed) so `dcmqrscp`'s HostTable PTR check succeeds. CI also
runs the overlay on port 12012.

```bash
# Inside test-client under the overlay:
echoscu +tls /dicom/certs/client-key.pem /dicom/certs/client-cert.pem \
    +cf /dicom/certs/ca-cert.pem \
    -aet TEST_SCU -aec DCMTK_PACS pacs-server "$PACS_PORT"
```

Use the default cleartext stack for the general suite (`./pacs.sh test all`).
`./pacs.sh test` detects `TLS_ENABLED=true` on `test-client` and fails fast on
cleartext-only suites (`all`, `echo`, `store`, `find`, `move`, `get`,
`transfer-syntax`, `load-smoke`, `concurrent-store`, `adhoc-cmove`) with guidance
to run `./pacs.sh test tls`, while permitting TLS-safe targets (`tls`,
`worklist`, `adhoc-peers`, `pixeldata`, `protocol-coverage`; under
`TLS_ENABLED=true`, `protocol-coverage` runs C-ECHO/C-STORE/C-FIND/C-GET over
mTLS and skips cleartext `movescu` sub-checks). To switch back to cleartext, run
`./pacs.sh down` and start again without `docker-compose.tls.yml`.
While TLS containers exist, `./pacs.sh up`, `reset` and `add-peer` keep the
overlay (see [Overlays and `pacs.sh`](#overlays-and-pacssh)).

For a TLS check without starting the PACS, run the
[independent storescp test](08_test_suite.md#independent-tls-runtime-check).
It uses an ephemeral container-local listener; no receiver profile or host
port is exposed.

### Adding Additional PACS Nodes

The defaults already use host ports 11112 (primary PACS), 11113 (secondary
PACS), 11114 (store receiver), and 11115 (worklist). The example below uses
11116 for a third PACS. It shares the configured internal `DICOM_PORT` and
host bind address with the existing services.

To add a third PACS node, extend `docker-compose.yml`:

```yaml
# Add to docker-compose.yml under services:
pacs-server-3:
  build: .
  container_name: pacs-server-3
  cap_drop:
    - ALL
  security_opt:
    - no-new-privileges:true
  read_only: true
  tmpfs:
    - /tmp:size=64m,mode=1777,nosuid,nodev,noexec
  environment:
    - ROLE=pacs-server
    - AE_TITLE=DCMTK_PAC3
    - DICOM_PORT=${DICOM_PORT:-11112}
    - STORAGE_DIR=/dicom/db
    - CONFIG_TEMPLATE=/etc/dcmtk/dcmqrscp-primary.cfg.template
    # Add other PACS nodes to this node's HostTable
    - PACS2_AE_TITLE=DCMTK_PAC2
    - STORESCP_AE_TITLE=STORE_SCP
    - TEST_SCU_AE_TITLE=TEST_SCU
  ports:
    - "${PACS_BIND_ADDR:-127.0.0.1}:11116:${DICOM_PORT:-11112}"
  volumes:
    - pacs3-data:/dicom/db
    - ./config:/etc/dcmtk:ro
  networks:
    - dicom-net
  healthcheck:
    test: ["CMD-SHELL", "/usr/local/bin/healthcheck-pacs.sh"]
    interval: 10s
    timeout: 5s
    retries: 3
    start_period: 60s

# Add under volumes:
# pacs3-data:
```

Then update the HostTable in the config templates to include the new node so
C-MOVE can route to it.

### Integration with External DICOM Servers

#### Connecting Orthanc

[Orthanc](https://www.orthanc-server.com/) is a lightweight DICOM server with a
REST API. To test interoperability, attach it to this environment's network.
Compose prefixes the network name with the project name, which defaults to
the folder name, so a default clone in `dcmtk-docker` uses
`dcmtk-docker_dicom-net`; `docker network ls` shows the name for another
folder or `COMPOSE_PROJECT_NAME`.

The `jodogne/orthanc` image takes its settings from its built-in
`/etc/orthanc/orthanc.json`, not from environment variables: AET `ORTHANC`,
DICOM port 4242 and REST user `orthanc` with password `orthanc`, which
`curl -u orthanc` asks for. It accepts C-STORE from any AE but answers C-FIND
only from AEs it knows, so the example registers `TEST_SCU` first.

```bash
# Start Orthanc alongside this environment
docker run -d --name orthanc \
    --network dcmtk-docker_dicom-net \
    -p 8042:8042 -p 4242:4242 \
    jodogne/orthanc

# Store from this PACS to Orthanc
docker compose exec test-client \
    storescu -v +sd -aet TEST_SCU -aec ORTHANC orthanc 4242 /dicom/testdata/ct/

# Let TEST_SCU query Orthanc (Port is used only if Orthanc connects back).
# With only a user name, curl asks for the password.
curl -u orthanc -X PUT http://localhost:8042/modalities/TEST_SCU \
    -d '{"AET": "TEST_SCU", "Host": "test-client", "Port": 104}'

# Query Orthanc via C-FIND
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec ORTHANC orthanc 4242 \
    -k QueryRetrieveLevel=STUDY -k PatientName="*" -k StudyInstanceUID

# Verify via Orthanc REST API
curl -u orthanc http://localhost:8042/studies
```

#### Connecting dcm4chee-arc

For enterprise-grade PACS testing with [dcm4chee](https://github.com/dcm4che/dcm4chee-arc-light):

```bash
# dcm4chee typically runs on port 11112 — use a different host port
# Store from this environment to dcm4chee
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCM4CHEE \
    +sd +r <dcm4chee-host> <dcm4chee-port> \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr
```

### Performance Tuning

#### MaxPDUSize

Controls the maximum Protocol Data Unit size for DICOM network communication.

| Value | Effect | Use Case |
|-------|--------|----------|
| `16384` (default) | Conservative, compatible | Standard testing |
| `65536` | Good balance | General purpose |
| `131072` | Maximum throughput | Bulk transfers, benchmarks |

```bash
# Set in .env
MAX_PDU_SIZE=65536
docker compose up -d --force-recreate
```

#### MaxAssociations

Controls how many concurrent DICOM connections dcmqrscp accepts.

| Value | Effect | Use Case |
|-------|--------|----------|
| `16` (default) | Moderate concurrency | Standard testing |
| `32` | Higher concurrency | Multi-client scenarios |
| `64` | Maximum concurrency | Stress testing |

Each association consumes memory. For stress testing, increase gradually and monitor
container memory usage with `docker stats`.

### CI/CD Integration Examples

#### GitHub Actions

> **Supply-chain note:** Replace `@v4` tags on `actions/checkout` and
> `actions/upload-artifact` with full 40-character commit SHAs in production CI
> workflows (and pin `ref:` to a tagged `dcmtk-docker` release such as `v0.9.0`).

```yaml
name: PACS Integration Tests

on: [push, pull_request]

jobs:
  pacs-tests:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          repository: kcenon/dcmtk-docker
          ref: v0.9.0
          path: dcmtk-docker

      - name: Start PACS environment (prebuilt GHCR image)
        working-directory: dcmtk-docker
        run: ./pacs.sh up --ghcr

      - name: Run DICOM tests
        working-directory: dcmtk-docker
        run: ./pacs.sh test

      - name: Collect logs on failure
        if: failure()
        working-directory: dcmtk-docker
        run: |
          docker compose logs > pacs-logs.txt
          ./pacs.sh status

      - name: Upload logs
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: pacs-logs
          path: dcmtk-docker/pacs-logs.txt

      - name: Cleanup
        if: always()
        working-directory: dcmtk-docker
        run: ./pacs.sh clean
```

#### GitLab CI

```yaml
pacs-integration:
  stage: test
  image: docker:24
  services:
    - docker:24-dind
  variables:
    DOCKER_HOST: tcp://docker:2376
    DOCKER_TLS_CERTDIR: "/certs"
  before_script:
    # docker:24 is Alpine-based and has no bash, which pacs.sh needs
    - apk add --no-cache bash
  script:
    - git clone https://github.com/kcenon/dcmtk-docker.git
    - cd dcmtk-docker
    - ./pacs.sh up
    - ./pacs.sh test
  after_script:
    - cd dcmtk-docker && ./pacs.sh clean
```

---

## 8. Troubleshooting Guide

### Quick Diagnosis

```bash
# 1. Are all containers running and healthy?
./pacs.sh status

# 2. Any errors in logs?
./pacs.sh logs

# 3. Can test-client reach PACS?
./pacs.sh echo localhost 11112

# 4. Is config correct?
docker compose exec pacs-server cat /tmp/dcmqrscp.cfg
```

### Common Issues

#### "Connection refused"

**Cause**: Service not running or wrong port.

```bash
# Check service status
docker compose ps pacs-server
# Should show "running (healthy)"

# Check the container is actually listening
docker compose exec pacs-server nc -zv localhost 11112
```

#### "Association rejected"

**Cause**: AE Title mismatch, or service not accepting connections.

```bash
# AE Titles are case-sensitive — verify exact match
docker compose exec pacs-server cat /tmp/dcmqrscp.cfg | grep AETable -A 5

# Try with verbose output
docker compose exec test-client \
    echoscu -d -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
```

#### C-FIND returns 0 results

**Cause**: No data stored in PACS, or query keys don't match.

```bash
# Verify data is in PACS
docker compose exec pacs-server ls -la /dicom/db/DCMTK_PACS/

# Check if index.dat exists (dcmqrscp database)
docker compose exec pacs-server ls -la /dicom/db/DCMTK_PACS/index.dat

# Store test data manually (target modality directories to skip dicom-templates/*.dump)
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr
```

#### C-MOVE fails / destination unreachable

**Cause**: Destination AE not in HostTable, or destination not listening.

```bash
# Check HostTable configuration
docker compose exec pacs-server cat /tmp/dcmqrscp.cfg | grep -A 10 "HostTable"

# Verify destination is reachable from PACS server
docker compose exec pacs-server echoscu storescp-receiver 11112

# Check destination is listening
docker compose exec storescp-receiver nc -zv localhost 11112
```

#### Image build fails

```bash
# Clean build (no cache)
docker compose build --no-cache

# Check Docker disk space
docker system df
```

#### Port already in use

```bash
# Check what's using the port
lsof -i :11112

# Change port in .env
echo "PACS1_HOST_PORT=21112" >> .env
docker compose up -d
```

### Debug Mode

Enable maximum logging detail:

```bash
# Set debug log level in .env
echo "LOG_LEVEL=debug" >> .env

# Restart with debug
docker compose up -d --force-recreate pacs-server

# Watch debug output
docker compose logs -f pacs-server
```

For individual command debugging, add `-d` flag:

```bash
# Debug C-ECHO
docker compose exec test-client \
    echoscu -d -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
```

---

## 9. Common Test Scenarios

### Scenario 1: Verify PACS Connectivity

```bash
# Test all SCP endpoints
./pacs.sh test echo
```

### Scenario 2: End-to-End Store and Query

```bash
# Store → Find → Verify
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 /dicom/testdata/ct/

findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="DOE*" \
    -k StudyDate \
    -k NumberOfStudyRelatedInstances \
    -k StudyInstanceUID
```

### Scenario 3: Full Store-Find-Move Workflow

```bash
# 1. Store images to PACS
storescu -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# 2. Find the stored study
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientID="PAT001" \
    -k StudyInstanceUID

# 3. Move to storescp-receiver
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem STORE_SCP \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

# 4. Verify files received
docker compose exec storescp-receiver ls -la /dicom/received/
```

### Scenario 4: Test External Application Integration

For full external SUT topologies (host vs. `dicom-net`, Linux `host-gateway` C-MOVE callbacks, mTLS client certificate export, restricted-mode PTR setup, and CI pipelines), see [13_pacs_integration_testing.md](13_pacs_integration_testing.md) ([한국어](13_pacs_integration_testing.kr.md)).

```bash
# From the host machine (requires DCMTK installed locally)

# Connect to primary PACS
echoscu -v -aet MY_APP -aec DCMTK_PACS localhost 11112

# Store files
storescu -v -aet MY_APP -aec DCMTK_PACS localhost 11112 /path/to/file.dcm

# Query
findscu -v -S -aet MY_APP -aec DCMTK_PACS localhost 11112 \
    -k QueryRetrieveLevel=STUDY -k PatientName="*" -k StudyInstanceUID
```

### Scenario 5: Automated Test Suite

```bash
# Run all tests
./pacs.sh test

# Run specific suite
./pacs.sh test echo
./pacs.sh test store
./pacs.sh test find
./pacs.sh test move

# Expected output:
# ========================================
#   DCMTK PACS Test Suite
# ========================================
#   ...
#   Results: N/N passed, 0 failed
# ========================================
# RESULT: ALL TESTS PASSED
```
