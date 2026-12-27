---
doc_id: "DCM-GUID-003"
doc_title: "DICOM Operations"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# DICOM Operations

Part of the dcmtk-docker documentation; start from the [README](../README.md).

## Start and Stop

```bash
# Start all services (recommended)
./pacs.sh up

# Or use docker compose directly
docker compose up -d

# Start specific services only
docker compose up -d pacs-server test-client

# View logs
./pacs.sh logs pacs-server

# Stop all services (keep data)
./pacs.sh down

# Stop and remove all data
docker compose down -v
```

## C-ECHO (Connectivity Test)

```bash
# Quick check via pacs.sh (auto-detects host/container)
./pacs.sh echo localhost 11112

# Check secondary PACS by overriding the Called AE Title
./pacs.sh echo localhost 11113 DCMTK_PAC2

# From test-client container
docker compose exec test-client \
    echoscu -v -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112

# From host (requires DCMTK installed locally)
echoscu -v -aet MY_SCU -aec DCMTK_PACS localhost 11112
```

## C-STORE (Send Images)

```bash
# Store generated test data to primary PACS
# (Target ct/mr/cr directly so non-DICOM files in dicom-templates/ are skipped)
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# Store a single file
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    pacs-server 11112 /dicom/testdata/ct/ct_pat001_1.dcm

# Store from host to PACS (requires DCMTK locally)
storescu -v -aet MY_SCU -aec DCMTK_PACS localhost 11112 /path/to/file.dcm
```

## C-FIND (Query)

```bash
# Find all studies
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="*" \
    -k PatientID \
    -k StudyDate \
    -k StudyDescription \
    -k StudyInstanceUID

# Find studies for a specific patient
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="DOE*" \
    -k StudyInstanceUID

# Find series within a study
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=SERIES \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1" \
    -k SeriesInstanceUID \
    -k Modality \
    -k SeriesDescription
```

## C-MOVE (Retrieve)

C-MOVE sends images from the PACS to a registered destination.
The destination (storescp-receiver, AE: `STORE_SCP`) is pre-configured in the
PACS HostTable.

```bash
# Retrieve a study to storescp-receiver
docker compose exec test-client \
    movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem STORE_SCP \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

# Check what storescp-receiver received
docker compose exec storescp-receiver ls -la /dicom/received/
```

## C-GET (Direct Retrieve)

C-GET returns matched instances over the requesting DICOM association, so it
needs no HostTable destination entry or separate `storescp` listener (and works
over mTLS when `docker-compose.tls.yml` is active).

```bash
# Retrieve a study directly into /tmp/cget-out inside test-client
docker compose exec test-client bash -c '
    mkdir -p /tmp/cget-out && \
    getscu -v -S -aet TEST_SCU -aec DCMTK_PACS \
        -od /tmp/cget-out pacs-server 11112 \
        -k QueryRetrieveLevel=STUDY \
        -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1" && \
    ls -la /tmp/cget-out
'
```

## Modality Worklist (MWL Query)

`mwl-server` (`wlmscpfs`, AE: `DCMTK_WLM`, host port `11115`, internal port
`11112`) serves Modality Worklist entries generated from the shared fixture
manifest.

```bash
# Query all scheduled procedure steps (-W: Modality Worklist model)
docker compose exec test-client \
    findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0010,0020" \
    -k "0040,0100[0].0008,0060" \
    -k "0040,0100[0].0040,0001" \
    -k "0040,0100[0].0040,0002"

# Filter by Modality (CT)
docker compose exec test-client \
    findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0008,0060=CT"

# Filter by ScheduledProcedureStepStartDate closed range (CT + MR)
docker compose exec test-client \
    findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0040,0002=20240101-20240228"
```

## Interactive Shell

```bash
# Open a shell via pacs.sh
./pacs.sh shell

# Or use docker compose directly
docker compose exec test-client bash

# All DCMTK tools are available:
# echoscu, storescu, findscu, movescu, getscu,
# dcmdump, dump2dcm, dcmodify, dcmconv, img2dcm, dcmqridx
```

## Connect External DICOM Application

Any DICOM-capable application can connect to the PACS via the host-mapped ports:

| Parameter | Value |
|-----------|-------|
| Host | `<docker-host-ip>` or `localhost` |
| Port | `11112` (primary), `11113` (secondary) |
| Called AE Title | `DCMTK_PACS` or `DCMTK_PAC2` |
| Calling AE Title | Any (Peers = ANY in test config — see [Security Notes](10_security.md)) |

For C-MOVE **from** the PACS **to** an external application, the application must be
registered in the dcmqrscp HostTable. Edit `config/dcmqrscp-primary.cfg.template`
to add the external peer:

```
HostTable BEGIN
  ...
  my_viewer  = (VIEWER_AE, host.docker.internal, 4242)
  all_peers  = test_client, store_scp, pacs2, my_viewer
HostTable END
```

Then rebuild: `docker compose up -d --build pacs-server`.

Or register an ad-hoc C-MOVE destination at runtime without editing templates:

```bash
./pacs.sh add-peer my_viewer VIEWER_AE host.docker.internal 4242
```

For complete external System Under Test (SUT) playbooks — including Linux `host-gateway` C-MOVE callbacks, attaching containerized SUTs to `dicom-net`, exporting mTLS client certs, restricted-mode PTR testing, and driving `dcmtk-docker` suites against foreign PACS servers — see [13_pacs_integration_testing.md](13_pacs_integration_testing.md) ([한국어](13_pacs_integration_testing.kr.md)).

## Protocol Capability Matrix and Boundaries

Verified DICOM capabilities across `dcmqrscp`, `storescp`, `wlmscpfs`, and SCU clients (`tests/test-find.sh`, `tests/test-move.sh`, `tests/test-get.sh`, `tests/test-protocol-coverage.sh`, `tests/test-transfer-syntax.sh`, `tests/test-tls.sh`):

| Area | Verified Scope | Boundary / Unsupported Notes |
|------|----------------|------------------------------|
| Query/Retrieve Models | Patient Root (`-P`: PATIENT/STUDY/SERIES/IMAGE, including `-P` C-GET) and Study Root (`-S`: STUDY/SERIES/IMAGE) | `dcmqrscp` drops `ModalitiesInStudy` at `STUDY` level; filter `Modality` at `SERIES` level |
| Search Filters | Wildcards (`*`, `?`), UTF-8 (`ISO_IR 192`) `PatientName` query + non-match, `AccessionNumber`, `List-of-UID` (`\`), exact dates and closed/open ranges (`StudyDate`, `PatientBirthDate`, `StudyTime`), invalid `QueryRetrieveLevel` rejection, negative zero-match | Custom private-tag query matching is not indexed |
| Query Lifecycle & Limits | `C-FIND-CANCEL` mid-stream termination (`findscu --cancel`), `12`-association concurrent `C-ECHO` + `C-FIND` burst (within `MAX_ASSOCIATIONS=16`), `AETable` storage quota enforcement (`MaxStudies` FIFO oldest-study eviction + `MaxBytesPerStudy` `0xA700` `OutOfResources` refusal preserving existing studies) | Server-side association limit defaults to `16` and requires restart to change; `dcmqrscp` `LastRecordedDate` uses 1-second granularity |
| Retrieval | C-MOVE (`STUDY`/`SERIES`/`IMAGE` + unknown destination `MoveDestinationUnknown` refusal); C-GET (`STUDY`/`SERIES`/`IMAGE`, Patient Root `-P` `PATIENT`, + empty retrieval) | C-MOVE requires peer registration in HostTable (`EXTRA_PEERS` or template); `movescu` has no TLS |
| Composite IODs | `CTImageStorage`, `MRImageStorage`, `ComputedRadiographyImageStorage`, `SecondaryCaptureImageStorage` (`RGB`), `UltrasoundMultiframeImageStorage`, `BasicTextSRStorage`, `EncapsulatedPDFStorage` (`application/pdf`), unrecognized SOP Class rejection | No proprietary private IOD storage profiles outside DCMTK defaults |
| Dataset Semantics | `SpecificCharacterSet=ISO_IR 192` (UTF-8), private creator/data tags, `4096`-byte PDU fragmentation, duplicate SOP Instance UID overwrite | Patched `dcmqrscp` is built with `-DDCMTK_WITH_ICU=OFF`, so ISO 2022 multi-byte escape-sequence character-set transcoding (`ISO 2022 IR 149`/`87`) is not performed during `C-FIND` matching; index stores no DICOMweb JSON/bulkdata model |
| Transfer Syntaxes | Uncompressed (`ExplicitVRLittleEndian`, `ImplicitVRLittleEndian`, `ExplicitVRBigEndian`), opt-in lossless (`JPEG Lossless`, `JPEG-LS`, `RLE`, `Deflated Explicit VR Little Endian` `1.2.840.10008.1.2.1.99`), explicit TS rejection | No JPEG 2000 / HTJ2K codec; `dcmqrscp` does not transcode compressed to uncompressed on C-MOVE |
| Security & Worklist | Mutual TLS (`+tls`/`+cf`/`-rc`) on PACS/storescp (verified across `test-tls.sh` and mTLS `test-protocol-coverage.sh`); Modality Worklist (`wlmscpfs`, `findscu -W`: universal, `Modality`, `ScheduledStationAETitle`, SPS `ScheduledProcedureStepStartDate` closed range, `PatientName` wildcard, `AccessionNumber`, negative zero-match) | `wlmscpfs` and `movescu` are cleartext-only; no DICOMweb, MPPS, Storage Commitment, or DIMSE delete |
