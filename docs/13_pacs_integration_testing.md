---
doc_id: "DCM-INTR-002"
doc_title: "PACS Integration Testing Guide - dcmtk-docker"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "INTR"
---

# PACS Integration Testing Guide - dcmtk-docker

> End-to-end engineering playbook for testing external DICOM applications,
> viewers, modalities, gateways, and PACS servers against `dcmtk-docker` as a
> deterministic DIMSE test peer.

> **Language:** **English** | [한국어](13_pacs_integration_testing.kr.md)

---

## Table of Contents

1. [Overview and Service Endpoint Contract](#1-overview-and-service-endpoint-contract)
2. [Integration Topologies](#2-integration-topologies)
3. [Deterministic Pre-Seeded Dataset and MWL Contract](#3-deterministic-pre-seeded-dataset-and-mwl-contract)
4. [Role-by-Role SUT Integration Playbooks](#4-role-by-role-sut-integration-playbooks)
5. [Lossless Codecs, Security Overlays, and Boundary Testing](#5-lossless-codecs-security-overlays-and-boundary-testing)
6. [Deterministic State Isolation Between Test Cases](#6-deterministic-state-isolation-between-test-cases)
7. [Automated CI/CD Pipeline Integration](#7-automated-cicd-pipeline-integration)
8. [External Integration Troubleshooting Matrix](#8-external-integration-troubleshooting-matrix)

---

## 1. Overview and Service Endpoint Contract

While [05_usage_guide.md](05_usage_guide.md) explains how to operate
`dcmtk-docker` itself, this guide focuses on integrating an **external System
Under Test (SUT)** — such as a DICOM viewer (`dicom_viewer`), an HL7/FHIR
modality gateway (`pacs_bridge`), a custom PACS server or router
(`pacs_system`), or any third-party DCMTK/dcm4che/pynetdicom/fo-dicom client —
with the five-service `dcmtk-docker` stack.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5-service Docker network and storage topology">
</picture>

### Service Endpoints

| Service | Default AE Title | Host Endpoint (`PACS_BIND_ADDR=127.0.0.1`) | Internal `dicom-net` Endpoint | Supported DIMSE Services |
|---------|------------------|--------------------------------------------|-------------------------------|--------------------------|
| `pacs-server` | `DCMTK_PACS` | `127.0.0.1:11112` | `pacs-server:11112` | C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET (pre-seeded archive) |
| `pacs-server-2` | `DCMTK_PAC2` | `127.0.0.1:11113` | `pacs-server-2:11112` | C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET (starts empty; multi-PACS peer) |
| `storescp-receiver` | `STORE_SCP` | `127.0.0.1:11114` | `storescp-receiver:11112` | C-ECHO, C-STORE (C-MOVE destination / standalone SCP sink) |
| `mwl-server` | `DCMTK_WLM` | `127.0.0.1:11115` | `mwl-server:11112` | C-ECHO, Modality Worklist C-FIND (`-W`) |
| `test-client` | `TEST_SCU` | *(no published port)* | `test-client` | Interactive SCU tools and built-in test suites |

### Scope Boundaries to Account For Up Front

- **Loopback-only binding by default**: Published host ports bind to
  `PACS_BIND_ADDR=127.0.0.1`. External machines on a LAN cannot reach the stack
  unless you intentionally bind a specific host interface in `.env` (never use
  `0.0.0.0` on untrusted networks; see [10_security.md](10_security.md)).
- **Classic DIMSE + MWL only**: `dcmtk-docker` provides classic DIMSE
  (`C-ECHO`, `C-STORE`, `C-FIND`, `C-MOVE`, `C-GET`), Modality Worklist
  (`wlmscpfs`), opt-in lossless transfer syntaxes, AE whitelisting, and
  incoming mTLS. It does **not** implement DICOMweb (WADO-RS/QIDO-RS/STOW-RS),
  MPPS, Storage Commitment, or JPEG 2000 transcoding.
- **Readiness gate before starting SUT tests**: Always run `./pacs.sh up` (or
  `docker compose up -d --wait`) and verify `./pacs.sh status` shows all five
  containers `healthy` before executing external test suites. `pacs-server`
  generates and indexes its seed archive before opening port `11112`.

---

## 2. Integration Topologies

Choose one of three integration topologies depending on whether your SUT runs
on the host, inside Docker, and whether your tests require PACS-initiated
`C-MOVE` callbacks.

### 2.1 Topology A — Host Process SUT to Published Loopback Ports

Use this topology when your SUT test binary (`ctest`, `pytest`, `mvn test`,
`cargo test`, `dotnet test`) runs directly on the Docker host and initiates all
DICOM associations outbound (`C-ECHO`, `C-STORE`, `C-FIND`, `C-GET`, MWL).

```bash
# 1. Start the PACS stack
./pacs.sh up

# 2. Export connection parameters to your SUT test suite
export SUT_PACS_HOST=127.0.0.1
export SUT_PACS_PORT=11112
export SUT_PACS_AE=DCMTK_PACS
export SUT_PACS2_PORT=11113
export SUT_PACS2_AE=DCMTK_PAC2
export SUT_STORESCP_PORT=11114
export SUT_STORESCP_AE=STORE_SCP
export SUT_MWL_PORT=11115
export SUT_MWL_AE=DCMTK_WLM
export SUT_CALLING_AE=MY_SUT_SCU

# 3. Quick smoke verification from the host (requires local DCMTK)
echoscu -v -aet "${SUT_CALLING_AE}" -aec "${SUT_PACS_AE}" "${SUT_PACS_HOST}" "${SUT_PACS_PORT}"
```

**Strengths**: Zero Docker configuration in the SUT; works identically on
Linux, macOS, and Windows; supports `C-ECHO`, `C-STORE`, `C-FIND`, `C-GET`,
MWL, and host-side mTLS (after exporting client certs; see Section 5.2).

### 2.2 Topology B — Containerized SUT Joining `dicom-net`

Use this topology when your SUT already runs in a container, when you run
bidirectional `C-MOVE` callbacks on Linux CI runners without NAT quirks, or
when you test against `docker-compose.restricted.yml` (which requires reverse
DNS PTR resolution; see Section 5.3).

```bash
# 1. Inspect the exact Docker bridge network name created by dcmtk-docker
docker network ls --filter name=dicom-net --format '{{.Name}}'
# Default when cloned into ./dcmtk-docker: dcmtk-docker_dicom-net
```

Attach an external container directly to that network:

```bash
docker run --rm \
  --network dcmtk-docker_dicom-net \
  --hostname sut-client \
  --name sut-client \
  -e PACS_HOST=pacs-server \
  -e PACS_PORT=11112 \
  -e PACS_AE=DCMTK_PACS \
  -e MWL_HOST=mwl-server \
  -e MWL_PORT=11112 \
  -e MWL_AE=DCMTK_WLM \
  my-sut-image:test
```

Or connect from your SUT's own `docker-compose.test.yml`:

```yaml
services:
  sut-runner:
    image: my-sut-image:test
    hostname: sut-client
    container_name: sut-client
    environment:
      PACS_HOST: pacs-server
      PACS_PORT: "11112"
      PACS_AE: DCMTK_PACS
      PACS2_HOST: pacs-server-2
      PACS2_PORT: "11112"
      PACS2_AE: DCMTK_PAC2
      MWL_HOST: mwl-server
      MWL_PORT: "11112"
      MWL_AE: DCMTK_WLM
    networks:
      - dicom-net

networks:
  dicom-net:
    external: true
    name: dcmtk-docker_dicom-net
```

**Important**: Inside `dicom-net`, every SCP listens on the **internal**
`DICOM_PORT` (`11112` by default), **not** on the host-mapped ports
(`11113`, `11114`, `11115`).

### 2.3 Topology C — Bidirectional C-MOVE Sub-Association Callbacks

`C-MOVE` requires the PACS server (`pacs-server`) to open a **new outbound TCP
association** back to the Move Destination AE Title (`-aem`) configured in its
`HostTable`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE query and outbound C-STORE sub-association sequence">
</picture>

#### Option C1: SUT Listener Inside `dicom-net` (Recommended for Linux & CI)

Run your SUT's C-STORE SCP listener on `dicom-net` (e.g., hostname `sut-scp`,
port `4242`, AE `SUT_SCP`) and register it dynamically with `./pacs.sh add-peer`:

```bash
./pacs.sh add-peer sut_scp SUT_SCP sut-scp 4242
```

Verify the rendered `HostTable` entry inside `pacs-server`:

```bash
docker compose exec pacs-server grep -A 10 "HostTable BEGIN" /tmp/dcmqrscp.cfg
```

Now trigger `C-MOVE` with Move Destination `-aem SUT_SCP`; `pacs-server`
connects directly over Docker DNS to `sut-scp:4242`.

#### Option C2: SUT Listener on the Host Machine (macOS/Windows vs. Linux)

- **macOS / Windows (Docker Desktop)**: Docker Desktop resolves
  `host.docker.internal` automatically inside containers. Start your SUT
  listener on port `4242` (bound to `0.0.0.0` or Docker host bridge) and
  register:
  ```bash
  ./pacs.sh add-peer sut_host SUT_HOST host.docker.internal 4242
  ```
- **Linux Docker Engine (including GitHub Actions Ubuntu runners)**:
  `host.docker.internal` is **not** injected automatically by Linux Docker
  Engine unless `extra_hosts` maps `host-gateway`. Create a local Compose
  override file (for example `docker-compose.host-gateway.yml`):
  ```yaml
  services:
    pacs-server:
      extra_hosts:
        - "host.docker.internal:host-gateway"
    pacs-server-2:
      extra_hosts:
        - "host.docker.internal:host-gateway"
  ```
  Start the stack with the override, bind your host SUT listener to `0.0.0.0:4242`
  (not `127.0.0.1:4242`, because traffic arrives on the Docker bridge interface,
  and ensure any host firewall allows traffic from the `dicom-net` bridge
  subnet), then register the peer:
  ```bash
  docker compose -f docker-compose.yml -f docker-compose.host-gateway.yml up -d --wait
  ./pacs.sh add-peer sut_host SUT_HOST host.docker.internal 4242
  ```
  Note that `./pacs.sh add-peer` automatically detects and preserves the active
  `-f` Compose overlay list via container labels.

> **Tip:** If your SUT only needs to verify DICOM image retrieval without
> opening an inbound TCP callback port, prefer **`C-GET`** (returns instances
> over the initiating association and works over mTLS) or route `C-MOVE` to the
> built-in `storescp-receiver` (`-aem STORE_SCP`) and inspect
> `/dicom/received`.

---

## 3. Deterministic Pre-Seeded Dataset and MWL Contract

When `GENERATE_TEST_DATA=true` (default), `pacs-server` pre-seeds and indexes a
deterministic 3-study / 13-instance dataset defined in
[scripts/fixture-manifest.sh](../scripts/fixture-manifest.sh), and `mwl-server`
serves matching Modality Worklist entries for the exact same patients.
`pacs-server-2` intentionally starts **empty** (`GENERATE_TEST_DATA=false`) so
multi-PACS forwarding and clean-archive tests have an empty target out of the
box.

### Pre-Seeded Studies (`OID_ROOT=1.2.826.0.1.3680043.8.499`)

| Patient ID | Patient Name | Sex | Modality | Accession | Study Date | Study Description | StudyInstanceUID | SeriesInstanceUID(s) | Instances |
|------------|--------------|-----|----------|-----------|------------|-------------------|------------------|----------------------|----------:|
| `PAT001` | `DOE^JOHN` | `M` | `CT` | `ACC001` | `20240115` | `CT Abdomen` | `<OID_ROOT>.1.1` | `<OID_ROOT>.1.1.1` (`Axial 5mm`) | `5` |
| `PAT002` | `SMITH^JANE` | `F` | `MR` | `ACC002` | `20240220` | `MR Brain` | `<OID_ROOT>.2.1` | `<OID_ROOT>.2.1.1` (`T1 Axial`, 3) + `<OID_ROOT>.2.1.2` (`T2 Axial`, 3) | `6` |
| `PAT003` | `WANG^LEI` | `M` | `CR` | `ACC003` | `20240310` | `Chest PA` | `<OID_ROOT>.3.1` | `<OID_ROOT>.3.1.1` (`Chest`) | `2` |

- **SOP Instance UID pattern**: `<SeriesInstanceUID>.<instance_number>` (1-based).
- **Study date range spanning all 3 studies**: `20240101-20240331`.
- **Guaranteed negative-test values**: `PatientID=NONEXISTENT`,
  `StudyInstanceUID=1.2.3.999.999.999`, `Modality=US`.
- **Matching MWL Scheduled Procedure Steps (`mwl-server`, `DCMTK_WLM`)**:
  - `ScheduledStationAETitle` (`0040,0001`): `MODALITY01` (override via `WLM_STATION_AE`)
  - `ScheduledStationName` (`0040,0010`): `STATION01`
  - `ScheduledPerformingPhysicianName` (`0040,0006`): `PHYSICIAN^A`
  - `ScheduledProcedureStepStartTime` (`0040,0003`): `120000`
  - `ScheduledProcedureStepStartDate` (`0040,0002`): `20240115` (CT), `20240220` (MR), `20240310` (CR)

### Enabling Synthetic PixelData & Relocating `OID_ROOT`

By default (`GENERATE_PIXEL_DATA=false`), fixtures carry metadata headers only
for fast startup. For viewer rendering, decompression, or SHA-256 pixel-payload
integrity tests, enable synthetic PixelData in `.env`:

```bash
# Conservative dimensions (CT 128x128, MR 128x128, CR 224x224)
GENERATE_PIXEL_DATA=true
PIXEL_DATA_PROFILE=conservative

# Or realistic diagnostic dimensions (CT 512x512, MR 256x256, CR 1024x1024)
PIXEL_DATA_PROFILE=realistic

# Optional: relocate every generated Study/Series/SOP UID under a custom root
OID_ROOT=1.2.826.0.1.3680043.8.499.9001
```

Apply changes cleanly with `docker compose up -d --wait`: `pacs-server` detects
the changed seed signature in `/dicom/db/DCMTK_PACS/.indexed` and automatically
regenerates and re-indexes `seed/` while preserving healthy external studies.

---

## 4. Role-by-Role SUT Integration Playbooks

### 4.1 DICOM Viewer / Workstation SUT (e.g., `dicom_viewer`)

Typical end-to-end verification sequence from a viewer or clinical workstation
connecting to `127.0.0.1:11112` (`DCMTK_PACS`):

1. **Connectivity (`C-ECHO`)**: Verify association negotiation and presentation
   context acceptance against `DCMTK_PACS` (`127.0.0.1:11112`).
2. **Worklist / Study Discovery (`C-FIND`)**:
   - Query `QueryRetrieveLevel=STUDY` with `PatientName="DOE*"` or
     `StudyDate="20240101-20240331"` and assert 1 study (`PAT001`) or 3 studies
     (`PAT001`–`PAT003`).
   - Query `QueryRetrieveLevel=SERIES` with `StudyInstanceUID="1.2.826.0.1.3680043.8.499.2.1"`
     and assert 2 series (`T1 Axial`, `T2 Axial`).
   - **Important DCMTK quirk**: `dcmqrscp` does **not** filter by
     `ModalitiesInStudy` at `STUDY` level. Always assert modality filtering at
     `SERIES` level using `Modality` (`0008,0060`), or verify client-side
     fallback behavior.
3. **Image Retrieval (`C-GET` or `C-MOVE`)**:
   - **Via `C-GET`**: Retrieve `1.2.826.0.1.3680043.8.499.1.1` directly over
     the requesting association; assert 5 CT instances received with intact
     `SOPInstanceUID`s and non-empty `PixelData` (when `GENERATE_PIXEL_DATA=true`).
   - **Via `C-MOVE`**: Register the viewer's local C-STORE SCP listener
     (Section 2.3), issue `C-MOVE` with `-aem <VIEWER_AE>`, and assert all 5
     instances arrive with `NumberOfCompletedSuboperations=5` and
     `NumberOfFailedSuboperations=0`.
4. **International Character Set & Multi-IOD Rendering**:
   - Store a dataset containing `SpecificCharacterSet=ISO_IR 192` (UTF-8, e.g.,
     Hangul `PatientName`), query it back via `C-FIND`, and verify exact UTF-8
     round-trip rendering.
   - Note that `dcmqrscp` is built with `-DDCMTK_WITH_ICU=OFF`, so ISO 2022
     escape-sequence transcoding (`ISO 2022 IR 149`/`87`) is not performed
     during `C-FIND` matching; use `ISO_IR 192` (UTF-8) for non-ASCII names.

### 4.2 Modality / Acquisition / HL7-FHIR Gateway SUT (e.g., `pacs_bridge`)

Typical acquisition or RIS/HIS gateway workflow combining `mwl-server`
(`127.0.0.1:11115`, `DCMTK_WLM`) and `pacs-server` (`127.0.0.1:11112`,
`DCMTK_PACS`):

1. **Fetch Scheduled Worklist (`MWL C-FIND -W`)**:
   ```bash
   # From host (requires local DCMTK) — query CT procedures scheduled in Jan-Feb 2024
   findscu -v -W -aet MODALITY01 -aec DCMTK_WLM 127.0.0.1 11115 \
       -k "0010,0010" \
       -k "0010,0020" \
       -k "0008,0050" \
       -k "0020,000d" \
       -k "0040,0100[0].0008,0060=CT" \
       -k "0040,0100[0].0040,0001=MODALITY01" \
       -k "0040,0100[0].0040,0002=20240101-20240228"
   ```
   Assert `PAT001` (`DOE^JOHN`, `ACC001`, `CT`) is returned and `PAT003` (`CR`,
   `20240310`) is excluded.
2. **Generate / Enrich DICOM Object**: Have your modality or gateway copy the
   worklist `PatientID`, `PatientName`, `AccessionNumber`, and
   `StudyInstanceUID` into newly acquired DICOM instances (with fresh
   `SeriesInstanceUID` and `SOPInstanceUID`).
3. **Archive via `C-STORE`**: Send the acquired instances to `127.0.0.1:11112`
   (`DCMTK_PACS`) — or to empty `127.0.0.1:11113` (`DCMTK_PAC2`) to isolate
   newly stored instances from pre-seeded fixtures.
4. **Confirm Archival (`C-FIND`)**: Query `DCMTK_PAC2` (`127.0.0.1:11113`) by
   `AccessionNumber` and `StudyInstanceUID` and assert the exact instance count
   and UIDs are indexed.

### 4.3 PACS Archive / Router / Multi-PACS Federation SUT (e.g., `pacs_system`)

When testing your own PACS server or DICOM router, `dcmtk-docker` supports
**two complementary directions**:

#### Direction 1 — Your SUT Routes/Federates Against `dcmtk-docker` Peers

- Use `DCMTK_PACS` (`11112`) as an upstream archive containing pre-seeded
  studies, `DCMTK_PAC2` (`11113`) as a secondary PACS federation peer, and
  `STORE_SCP` (`11114`) as a lightweight downstream sink.
- After your router forwards studies to `STORE_SCP` (`127.0.0.1:11114`),
  assert received files directly on the sink volume:
  ```bash
  docker compose exec -T storescp-receiver ls -1 /dicom/received/
  ```

#### Direction 2 — Run `dcmtk-docker`'s Built-In Suites Against Your Foreign PACS SUT

`scripts/fixture-manifest.sh` and `tests/test-*.sh` honor `PACS_HOST`,
`PACS_PORT`, `PACS_AE_TITLE`, and `OID_ROOT`, allowing `test-client` to act as
an automated compliance harness against an external PACS implementation (such
as `pacs_system`, Orthanc, or dcm4chee).

> **Note:** `./pacs.sh test` forwards only `LOAD_SMOKE_*` environment
> variables. To target a foreign PACS, invoke `docker compose exec -T` directly
> with `-e` overrides.

```bash
# Example: external PACS running on dicom-net as "my-pacs:11112" (AE: MY_PACS)
# (Or on host via host.docker.internal:4242 on macOS/Windows or Linux with host-gateway)

# 1. Seed the external PACS with the synthetic fixture directories
#    (Target ct/mr/cr directly to skip non-DICOM files under dicom-templates/)
docker compose exec -T test-client \
    storescu -v -aet TEST_SCU -aec MY_PACS \
    +sd +r my-pacs 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# 2. Run C-ECHO, C-FIND, C-GET, and protocol-coverage suites against MY_PACS
docker compose exec -T \
    -e PACS_HOST=my-pacs \
    -e PACS_PORT=11112 \
    -e PACS_AE_TITLE=MY_PACS \
    test-client bash -c '
        /tests/test-echo.sh &&
        /tests/test-find.sh &&
        /tests/test-get.sh &&
        /tests/test-protocol-coverage.sh
    '
```

To avoid UID collisions with existing studies in your external PACS, set a
custom `OID_ROOT` in `.env` before starting `test-client` so the generated
files and every test assertion share the same isolated UID namespace.

---

## 5. Lossless Codecs, Security Overlays, and Boundary Testing

### 5.1 Lossless Compressed Transfer Syntaxes

Test your SUT's codec negotiation by switching `DICOM_TRANSFER_SYNTAX` (and
matching `DICOM_MOVE_TRANSFER_SYNTAX` for compressed `C-MOVE` sub-associations)
in `.env` or environment variables:

| Preset | Transfer Syntax UID | Notes |
|--------|---------------------|-------|
| `uncompressed` *(default)* | Implicit/Explicit VR LE, Explicit VR BE | Broadest baseline interoperability |
| `jpeg-lossless` | `1.2.840.10008.1.2.4.70` | Lossless JPEG Process 14 SV1 |
| `jpeg-ls-lossless` | `1.2.840.10008.1.2.4.80` | JPEG-LS Lossless |
| `rle-lossless` | `1.2.840.10008.1.2.5` | RLE Lossless |
| `deflated` | `1.2.840.10008.1.2.1.99` | Deflated Explicit VR Little Endian |

```bash
DICOM_TRANSFER_SYNTAX=jpeg-ls-lossless \
DICOM_MOVE_TRANSFER_SYNTAX=jpeg-ls-lossless \
GENERATE_PIXEL_DATA=true \
docker compose up -d --wait
```

**Boundary**: `dcmqrscp` in DCMTK `3.6.9` does **not** transcode compressed
PixelData on the fly during `C-MOVE`. If you store a compressed study, ensure
`DICOM_MOVE_TRANSFER_SYNTAX` matches the stored encoding (or that your SUT
proposes the matching transfer syntax during `C-GET`).

### 5.2 External Client Mutual TLS (mTLS) (`docker-compose.tls.yml`)

When started with `docker-compose.tls.yml`, `pacs-server` (`11112`),
`pacs-server-2` (`11113`), and `storescp-receiver` (`11114`) enforce strict
mutual TLS (`+tls` / `+cf` / `-rc`). An ephemeral CA signs X.509 v3 server and
client certificates and immediately destroys `ca-key.pem`. `test-client` mounts
only the client trust bundle (`tls-client-certs`) read-only at **`/dicom/certs`**.

#### Exporting Client Certificates for an External Host SUT

```bash
# 1. Start the mTLS overlay
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --wait

# 2. Export ca-cert.pem, client-cert.pem, and client-key.pem to the host
mkdir -p ./tmp-tls-client
docker compose -f docker-compose.yml -f docker-compose.tls.yml \
    cp test-client:/dicom/certs/. ./tmp-tls-client/
chmod 0600 ./tmp-tls-client/client-key.pem

# 3. Verify mTLS connectivity from the host with peer + hostname verification
echoscu -v \
    +tls ./tmp-tls-client/client-key.pem ./tmp-tls-client/client-cert.pem \
    +cf ./tmp-tls-client/ca-cert.pem -rc \
    -aet MY_TLS_SUT -aec DCMTK_PACS localhost 11112
```

- **Default server SANs**: The generated server certificate includes
  `DNS:pacs-server`, `DNS:pacs-server-2`, `DNS:storescp-receiver`,
  `DNS:localhost`, and `IP:127.0.0.1`, so connecting to `localhost` or
  `127.0.0.1` passes strict SAN hostname/IP verification out of the box.
- **Custom hostnames or LAN IPs**: Set `TLS_SERVER_SAN` before starting the TLS
  overlay (for example `TLS_SERVER_SAN="DNS:pacs.test.local,IP:10.0.0.50"`).
  Changing `TLS_SERVER_SAN` automatically triggers atomic certificate renewal
  via `.san.sig`.
- **Negative TLS test cases to run from your SUT**:
  1. **Plaintext rejected**: Send unencrypted `C-ECHO` to `127.0.0.1:11112`;
     assert TCP/TLS handshake failure.
  2. **Missing client cert rejected**: Connect with TLS server CA verification
     only (no client cert/key); assert mTLS handshake alert (`-rc`).
  3. **Untrusted client CA rejected**: Present a self-signed client certificate
     signed by a rogue CA; assert handshake rejection.
- **TLS protocol boundaries**: `mwl-server` (`wlmscpfs`, port `11115`) and
  outgoing `C-MOVE` sub-associations remain cleartext in DCMTK `3.6.9`. Use
  **`C-GET`** when testing end-to-end encrypted image retrieval.
- **Cleanup**: Delete `./tmp-tls-client/` after tests finish so ephemeral
  private keys are never committed or left behind.

### 5.3 Restricted Calling-AE Whitelist (`docker-compose.restricted.yml`)

Under `docker-compose.restricted.yml`, `pacs-server` and `pacs-server-2` switch
their `AETable` `Peers` field from `ANY` to `all_peers`.

**Critical DCMTK behavior**: In restricted mode, `dcmqrscp` validates **both**
the `Calling AE Title` **and** a **reverse DNS (PTR) lookup** of the client's
source IP against the hostname listed in `HostTable`.

- Because connections from the Docker host arrive via the Docker bridge gateway
  IP (e.g., `172.18.0.1`) whose PTR does not match a Docker service name,
  **test restricted-mode access control using Topology B (a containerized SUT on
  `dicom-net`)**:

```bash
# 1. Start restricted overlay authorizing container "sut-client" (AE: SUT_ALLOWED)
#    for inbound associations via EXTRA_PEERS_ALLOW_INBOUND=true
EXTRA_PEERS="sut_allowed=SUT_ALLOWED:sut-client:11112" \
EXTRA_PEERS_ALLOW_INBOUND=true \
docker compose -f docker-compose.yml -f docker-compose.restricted.yml up -d --wait

# 2. Positive test: container named/hostname "sut-client" with Calling AE "SUT_ALLOWED" succeeds
docker run --rm --network dcmtk-docker_dicom-net --name sut-client --hostname sut-client \
    my-sut-image:test --host pacs-server --port 11112 --aet SUT_ALLOWED --aec DCMTK_PACS

# 3. Negative test: unauthorized Calling AE "ROGUE_AE" is rejected (BadAEService / Association Rejected)
docker run --rm --network dcmtk-docker_dicom-net --name sut-client --hostname sut-client \
    my-sut-image:test --host pacs-server --port 11112 --aet ROGUE_AE --aec DCMTK_PACS
```

You can also stack `docker-compose.restricted.yml` and `docker-compose.tls.yml`
in **either `-f` order** to test mTLS + AE whitelist enforcement simultaneously.

### 5.4 Quota, PDU Fragmentation, and Concurrency Boundary Testing

Override these `.env` settings (then run `docker compose up -d --wait`) to test
how your SUT handles protocol limits and graceful error recovery:

| Variable | Default | Integration Test Purpose |
|----------|---------|--------------------------|
| `MAX_PDU_SIZE` | `16384` | Set to `4096` to verify SUT P-DATA-TF fragmentation/reassembly |
| `MAX_ASSOCIATIONS` | `16` | Verify SUT connection pooling, retries, and backoff under concurrency |
| `MAX_STUDIES` | `200` | Lower (e.g., `2`) to test archive FIFO eviction behavior |
| `MAX_BYTES_PER_STUDY` | `1024mb` | Lower (e.g., `16kb`) to verify SUT handling of `0xA700` `OutOfResources` C-STORE refusal |

---

## 6. Deterministic State Isolation Between Test Cases

Choose the lightest reset level that satisfies your test case's preconditions:

| Goal | Command | Speed | Resulting State |
|------|---------|-------|-----------------|
| Clean only `C-MOVE` sink (`storescp-receiver`) | `docker compose exec -T test-client sh -c 'rm -rf /dicom/received/*'` | `< 1s` | `pacs-server` untouched; `/dicom/received` empty |
| Wipe both PACS archives to **empty** (no re-seeding) | See empty-archive snippet below | `~3s` | `DCMTK_PACS` and `DCMTK_PAC2` empty (0-byte `.indexed` marker prevents auto-seeding) |
| Full clean re-seed of all 4 volumes | `./pacs.sh reset` | `~10-20s` | `DCMTK_PACS` re-seeded (`13` instances), `DCMTK_PAC2` empty, `STORE_SCP` empty, `DCMTK_WLM` regenerated |
| Remove host-side generated fixtures (`./data/{ct,mr,cr}`) | `./pacs.sh clean-data` | `< 1s` | Preserves `data/dicom-templates/` |

### Fast Empty-Archive Wipe Snippet (Without Re-Seeding)

```bash
for svc in pacs-server pacs-server-2; do
    docker compose exec -T "${svc}" sh -c '
        find /dicom/db -mindepth 1 -delete 2>/dev/null || true
        mkdir -p "/dicom/db/${AE_TITLE}"
        touch "/dicom/db/${AE_TITLE}/.indexed"
    '
done
docker compose restart pacs-server pacs-server-2
docker compose up -d --wait
```

Because `touch` creates a **0-byte** `.indexed` file, `scripts/entrypoint.sh`
treats it as an intentional empty-archive marker and restarts `dcmqrscp` with
an empty `index.dat` rather than re-seeding `PAT001`–`PAT003`.

---

## 7. Automated CI/CD Pipeline Integration

### Pattern A — GitHub Actions Using Prebuilt GHCR Image (Fastest CI Startup)

Instead of compiling patched C++17 `dcmqrscp` from source on every downstream
CI run (~3–4 minutes), check out `dcmtk-docker` pinned to a release tag and
override the Compose image with the signed multi-arch (`amd64`/`arm64`) GHCR
image `ghcr.io/kcenon/dcmtk-docker:v0.8.1`:

> **Supply-chain note:** Pin external GitHub Actions (`actions/checkout`,
> `actions/upload-artifact`) to full 40-character commit SHAs and pin
> `dcmtk-docker` to a tagged release (`ref: v0.8.1`) or an immutable GHCR
> digest (`ghcr.io/kcenon/dcmtk-docker:v0.8.1@sha256:...`).

```yaml
name: External PACS Integration Tests

on: [push, pull_request]

jobs:
  pacs-integration:
    runs-on: ubuntu-latest
    timeout-minutes: 20
    steps:
      - name: Checkout SUT repository
        uses: actions/checkout@<40-char-commit-sha>

      - name: Checkout dcmtk-docker test peer
        uses: actions/checkout@<40-char-commit-sha>
        with:
          repository: kcenon/dcmtk-docker
          ref: v0.8.1
          path: dcmtk-docker

      - name: Start prebuilt dcmtk-docker stack (no C++ rebuild)
        working-directory: dcmtk-docker
        run: |
          cat > docker-compose.ghcr.yml <<'EOF'
          services:
            pacs-server:       { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            pacs-server-2:     { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            storescp-receiver: { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            mwl-server:        { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            test-client:       { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
          EOF
          cp env.default .env
          HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
            docker compose -f docker-compose.yml -f docker-compose.ghcr.yml \
            up -d --no-build --wait --wait-timeout 120
          ./pacs.sh status

      - name: Run SUT PACS integration suite
        env:
          PACS_HOST: 127.0.0.1
          PACS_PORT: "11112"
          PACS_AE_TITLE: DCMTK_PACS
          PACS2_PORT: "11113"
          PACS2_AE_TITLE: DCMTK_PAC2
          STORESCP_PORT: "11114"
          STORESCP_AE_TITLE: STORE_SCP
          MWL_PORT: "11115"
          MWL_AE_TITLE: DCMTK_WLM
        run: |
          # Replace with your project's test command (ctest, pytest, mvn test, etc.)
          ./scripts/run-pacs-integration-tests.sh

      - name: Collect PACS diagnostics on failure
        if: failure()
        working-directory: dcmtk-docker
        run: |
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml logs --no-color > pacs-logs.txt
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml exec -T pacs-server cat /tmp/dcmqrscp.cfg > dcmqrscp-primary.cfg || true

      - name: Upload PACS diagnostics on failure
        if: failure()
        uses: actions/upload-artifact@<40-char-commit-sha>
        with:
          name: pacs-integration-diagnostics
          path: |
            dcmtk-docker/pacs-logs.txt
            dcmtk-docker/dcmqrscp-primary.cfg

      - name: Tear down PACS stack
        if: always()
        working-directory: dcmtk-docker
        run: |
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml down -v --remove-orphans
```

### Pattern B — Test-Runner Lifecycle Checklist

For `CTest`, `pytest`, `JUnit`, or `Go test` integration suites:

1. **Session setup**: Verify `127.0.0.1:11112`–`11115` are healthy (`./pacs.sh status` or `C-ECHO` probe) and fail fast with actionable error text if the stack is not running.
2. **Per-test UID isolation**: Generate unique `StudyInstanceUID` / `SOPInstanceUID` suffixes per test case when writing via `C-STORE`, or run against empty `DCMTK_PAC2` (`11113`) so tests do not interfere with pre-seeded `PAT001`–`PAT003` assertions.
3. **Artifact capture on failure**: Dump `docker compose logs pacs-server` and `/tmp/dcmqrscp.cfg` so DIMSE status codes, negotiated transfer syntaxes, and `HostTable` mappings are preserved in CI logs.

---

## 8. External Integration Troubleshooting Matrix

| Symptom | Likely Root Cause | Verification and Fix |
|---------|-------------------|----------------------|
| `C-MOVE` fails on Linux when destination is `host.docker.internal` | Linux Docker Engine does not map `host.docker.internal` unless `extra_hosts` is set, or host listener bound `127.0.0.1` instead of `0.0.0.0` | Add `extra_hosts: ["host.docker.internal:host-gateway"]` override (Section 2.3) and bind host listener to `0.0.0.0`, or move SUT into `dicom-net` (Topology B) / use `C-GET` |
| `Association Rejected` (`BadAEService`) under `docker-compose.restricted.yml` from host | Host traffic arrives from Docker bridge gateway IP whose reverse DNS PTR does not match `HostTable` | Run SUT container on `dicom-net` with matching `--hostname` and `EXTRA_PEERS` + `EXTRA_PEERS_ALLOW_INBOUND=true` (Section 5.3) |
| `C-MOVE` fails with `0xC000` or sub-operation failure for compressed studies | `dcmqrscp` does not transcode; `DICOM_MOVE_TRANSFER_SYNTAX` differs from stored transfer syntax | Set `DICOM_MOVE_TRANSFER_SYNTAX` equal to `DICOM_TRANSFER_SYNTAX` (Section 5.1) or retrieve via `C-GET` with matching presentation contexts |
| `C-FIND` with `ModalitiesInStudy=CT` returns all 3 studies | `dcmqrscp` ignores `ModalitiesInStudy` as a `STUDY`-level filter | Filter using `Modality` (`0008,0060`) at `QueryRetrieveLevel=SERIES` (Section 4.1) |
| Host mTLS client fails certificate SAN verification | Connecting to a non-localhost LAN IP or custom hostname absent from default server SANs | Connect via `localhost` / `127.0.0.1`, or set `TLS_SERVER_SAN` before starting `docker-compose.tls.yml` (Section 5.2) |
| `C-FIND` returns 0 studies after running `./pacs.sh test store` or `./pacs.sh test all` | Those suites wipe `/dicom/db` and plant a 0-byte `.indexed` marker before storing | Run `./pacs.sh reset` to restore the 13 pre-seeded instances (Section 6) |
| `storescu +sd +r ... /dicom/testdata` aborts partway | `/dicom/testdata/dicom-templates/*.dump` contains non-DICOM text templates | Always pass `/dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr` explicitly |
| Connection refused on port `11113` / `11114` / `11115` inside `dicom-net` | Container used host-mapped ports instead of internal `DICOM_PORT` (`11112`) | Inside `dicom-net`, always connect to `<service-name>:11112` (Section 1 & 2.2) |

For deeper reference, see [07_dicom_operations.md](07_dicom_operations.md),
[08_test_suite.md](08_test_suite.md), [09_configuration.md](09_configuration.md),
[10_security.md](10_security.md), [11_troubleshooting.md](11_troubleshooting.md),
and [ECOSYSTEM.md](ECOSYSTEM.md).
