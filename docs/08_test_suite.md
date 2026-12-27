---
doc_id: "DCM-QUAL-001"
doc_title: "Test Suite"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "QUAL"
---

# Test Suite

Part of the dcmtk-docker documentation; start from the [README](../README.md).

## Run All Tests

```bash
./pacs.sh test
```

## Run Individual Tests

```bash
./pacs.sh test echo     # Connectivity
./pacs.sh test store    # Image archival
./pacs.sh test find     # Query
./pacs.sh test move     # Retrieval
./pacs.sh test get      # C-GET study retrieval and exact content checks
./pacs.sh test pixeldata  # PixelData smoke (opt-in, see below)
./pacs.sh test worklist   # Modality Worklist (wlmscpfs / findscu -W) queries
./pacs.sh test adhoc-peers # Ad-hoc EXTRA_PEERS HostTable injection checks
./pacs.sh test adhoc-cmove # Ad-hoc EXTRA_PEERS C-MOVE end-to-end (skips unless ADHOC_DEST_AE is set)
./pacs.sh test transfer-syntax  # Default and opt-in lossless transfer-syntax matrix
./pacs.sh test load-smoke # Operational load smoke (parallel C-STORE + C-FIND)
./pacs.sh test concurrent-store # Parallel multi-writer C-STORE integrity (isolated stack)
./pacs.sh test protocol-coverage # Composite IODs, UTF-8, private tags, PDU, TS rejection, duplicate UID, quotas
./pacs.sh test tls        # mTLS verification across TLS-capable SCPs (skips unless TLS overlay active)
```

### Transfer syntax compatibility

The synthetic data generator emits every instance as Explicit VR Little
Endian. The `transfer-syntax` suite (`tests/test-transfer-syntax.sh`) takes
that source instance and uses `dcmconv` to convert it to the three
uncompressed syntaxes that `dcmqrscp` accepts with its default options,
then verifies that `storescu` sends each one to the primary PACS without
converting it and that the PACS archives it in that syntax:

| Label            | Transfer Syntax UID    | `dcmconv` flag |
|------------------|------------------------|----------------|
| explicit-vr-le   | 1.2.840.10008.1.2.1    | `+te`          |
| implicit-vr-le   | 1.2.840.10008.1.2      | `+ti`          |
| explicit-vr-be   | 1.2.840.10008.1.2.2    | `+tb`          |

Set `DICOM_TRANSFER_SYNTAX` to opt into one lossless compressed syntax in
addition to the defaults. The same preset reaches both PACS nodes and the
C-MOVE receiver. `DICOM_MOVE_TRANSFER_SYNTAX` separately selects PACS
outgoing proposals and defaults to `uncompressed`.

| Preset | Transfer Syntax UID | Encoder / decoder | Incoming / outgoing flags |
|--------|---------------------|-------------------|---------------------------|
| `jpeg-lossless` | 1.2.840.10008.1.2.4.70 | `dcmcjpeg +e1` / `dcmdjpeg` | `+xs` / `-xs` |
| `jpeg-ls-lossless` | 1.2.840.10008.1.2.4.80 | `dcmcjpls +el` / `dcmdjpls` | `+xt` / `-xt` |
| `rle-lossless` | 1.2.840.10008.1.2.5 | `dcmcrle` / `dcmdrle` | `+xr` / `-xr` |
| `deflated` | 1.2.840.10008.1.2.1.99 | `dcmconv +td` / `dcmconv +te` | `+xd` / `-xd` |

Persist the setting in `.env`, then recreate the services:

```bash
# In .env:
# DICOM_TRANSFER_SYNTAX=jpeg-lossless
# GENERATE_PIXEL_DATA=true
docker compose up -d --build --wait
./pacs.sh test transfer-syntax
```

The suite uses the corresponding lossless codec (`dcmcjpeg`/`dcmcjpls`/`dcmcrle`,
or `dcmconv +td`/`+te` for `deflated`), requires PixelData,
checks the encoded TransferSyntaxUID, and proves the actual accepted C-STORE
syntax using one combined presentation context. The stored object must have
the selected syntax and its decoded SOP UID, selected metadata, and full
PixelData must match the original. With a matching outgoing preference, an
IMAGE-level C-MOVE must also deliver exactly one object in that syntax. The
original uncompressed instance is restored, including on failure, so later
suites retain their fixture catalog. `/tmp/transfer-syntax-*` retains the latest
run's evidence (prior `/tmp/transfer-syntax-*` directories are pruned at suite
start so repeated runs cannot fill the `256m` `/tmp` tmpfs).
CI runs the complete suite once per incoming preset, including uncompressed
retrieval, then recreates the PACS with the matching outgoing preference and
runs the compressed C-MOVE check:

```bash
DICOM_TRANSFER_SYNTAX=jpeg-lossless DICOM_MOVE_TRANSFER_SYNTAX=jpeg-lossless \
    docker compose up -d --wait
./pacs.sh test transfer-syntax
```

DCMTK 3.6.9's `dcmqrscp` does not transcode compressed PixelData. Its C-MOVE
proposal uses one transfer-syntax list per SOP class, so a compressed outgoing
preference can make an uncompressed object fail delivery. Select an outgoing
preference matching the stored encoding for a homogeneous retrieval; mixed
compressed/uncompressed studies requiring transcoding are not supported by
these presets. Keep the default outgoing setting for the general suite.
The default outgoing setting cannot retrieve compressed objects to an
uncompressed-only receiver. A profile alone cannot add the missing codec
conversion to the PACS daemon.

The default `uncompressed` passes no extra flags. Each compressed preset
accepts one compressed syntax plus the three uncompressed ones; accepting
several compressed syntaxes at once would require an association negotiation
profile and is outside these presets. Unknown values fail startup. The image
has no JPEG 2000 codec and this suite makes no JPEG 2000 support claim.

## Load Smoke Testing

The `load-smoke` suite drives the PACS with parallel `storescu` workers
and concurrent `findscu` queries. It tests normal load below the configured
association limit; every store and query must succeed. Deliberate saturation
is a separate diagnostic experiment, not a passing mode of this suite.

```bash
# Defaults are conservative so the suite stays inside ~1-2 min of CI budget
./pacs.sh test load-smoke

# Probe a heavier mix below the default MAX_ASSOCIATIONS=16 ceiling
LOAD_SMOKE_PARALLEL=4 LOAD_SMOKE_REPEAT=3 ./pacs.sh test load-smoke
```

| Env var | Default | Purpose |
|---------|---------|---------|
| `LOAD_SMOKE_PARALLEL` | `2` | Number of parallel `storescu` workers |
| `LOAD_SMOKE_REPEAT` | `2` | Iterations of `storescu` per worker |
| `LOAD_SMOKE_TIMEOUT` | `60` | Per-association timeout in seconds |
| `LOAD_SMOKE_FIND_REPS` | `5` | Concurrent `findscu` iterations (0 disables the probe) |

`pacs.sh test` forwards these four variables from the invoking environment
to the running test container, including when running `test all`. Unset
variables retain the test script's defaults; no container recreation is needed.

The suite snapshots the CT/MR/CR source fixtures and checks their exact SOP
Instance UID set against IMAGE-level queries and retrieval into an empty
`storescp-receiver`, before and after load. Retrieved metadata and full
PixelData hashes must match. A missing instance already present at startup
fails before workers run; only an empty fixture catalog is seeded.

Malformed settings fail instead of silently selecting a different workload.
Raising concurrency above `MAX_ASSOCIATIONS` may legitimately reject an
association, but the resulting run still fails this normal-load test. Storage
errors must never be accepted as association-limit backpressure.

Run suites in separate Compose projects: this check clears the synthetic
receiver volume between retrievals. On failure it prints diagnostic tails
and retains the workspace in `test-client` at the reported `/tmp/load-smoke-*`
path; copy it before destroying the container. `scripts/test-load-verdict.sh`
exercises missing-file, failed-store, and failed-query negative cases on an
isolated stack, restoring injected faults afterward.

### Concurrent storage and recovery

Run `./pacs.sh test concurrent-store` on a fresh, isolated stack. It uses four
writers per PACS, ten associations per writer, and concurrent queries. Both
PACS must preserve the exact query, on-disk, and retrieved UID sets and full
metadata/PixelData hashes. The first phase repeats the fixture UIDs; the
second adds four disjoint sets, preserving the original fixtures as well.
The test-client mounts both PACS storage volumes read-only for inventories.

The host runner `bash scripts/test-storage-recovery.sh` also performs
bidirectional PACS-to-PACS C-MOVE, three restarts, aborted mid-dataset
C-STORE orphan-file verification (confirming zero 0-byte `.dcm` files remain),
simulated 0-byte crash-orphan `.dcm` recovery across `SIGKILL`, graceful
`pacs-server-2` restart under active `storescu` load, active-load `SIGKILL`
of `pacs-server-2` while receiving probes (verifying zero orphans, `dcmftest`
cleanliness, all 65 baseline instances preserved, and post-crash writability),
container recreation with `GENERATE_TEST_DATA=false` (confirming
`read_only: true` and `pacs-data` self-containment), container recreation with
volumes retained, an idle secondary `SIGKILL`, direct corrupt `index.dat`
auto-recovery, truncated `index.dat` + collision-safe `.corrupt` sibling
reconciliation, corrupt non-zero `.dcm` quarantine (bad Part 10 headers +
truncated bodies moved to `.corrupt/`), recursive `seed/` corruption
self-healing (both bad header on normal restart and truncated body with corrupt
`index.dat`), external non-seed study preservation
(`C-FIND` + `getscu` round-trip), and live `OID_ROOT`/`WLM_STATION_AE`
re-seeding across `pacs-server` and `mwl-server`. It verifies the complete
instance set after recovery events (while `index.dat` itself uses file locking
without a WAL during live writes, startup sweeps delete 0-byte `.dcm` orphans,
quarantine unparseable blobs collision-safely into `.corrupt/`, and
automatically rebuild corrupt, truncated, or drifted `index.dat` files on
restart from all healthy `.dcm` objects on disk). It leaves the reported
test-client workspace available for inspection. Use a fresh project for another
full run because the disjoint instances intentionally remain stored. This
dedicated CI suite runs separately from `test all`, which retains the shorter
functional and load-smoke sequence. CI enables generated PixelData for the
recovery job.

The image rebuilds `dcmqrscp` from the matching Debian source package and
applies `patches/atomic-store-filenames.patch` strictly with `patch --fuzz=0 -p1`
so any upstream source drift fails the build cleanly instead of applying with
fuzz. Upstream filename generation
checks existence before the later dataset save; concurrent association
processes can choose the same absent path. Exclusive atomic creation reserves
each path before it is returned. A build-time multiprocess regression must
fail against the distribution library and pass against the patched library.
The runtime PACS uses its source version's built-in DICOM dictionary; other
tools retain Debian's dictionary configuration. The patch and source copyright
notice are included under `/usr/share/doc/dcmtk/` in the image.

## Test Data

Synthetic DICOM files are generated automatically at first startup:

| Patient | PatientID | Modality | Series | Instances | Study Description |
|---------|-----------|----------|--------|-----------|-------------------|
| DOE^JOHN | PAT001 | CT | 1 | 5 | CT Abdomen |
| SMITH^JANE | PAT002 | MR | 2 (T1, T2) | 6 | MR Brain |
| WANG^LEI | PAT003 | CR | 1 | 2 | Chest PA |

The patients, counts, and descriptions come from `scripts/fixture-manifest.sh`
(see [Test-data manifest](#test-data-manifest-single-source-of-truth)).

To add custom DICOM files, place them in the `data/` directory.
They will be available in the test-client at `/dicom/testdata/`.

### Source fixtures vs generated artifacts

The `data/` directory mixes two kinds of content. Only the source fixtures are
tracked in git; generated artifacts are ignored via `.gitignore` and can be
wiped safely.

| Path | Kind | Tracked | Notes |
|------|------|---------|-------|
| `data/dicom-templates/` | Reference template | Yes | Reference `dump2dcm` templates preserved by `clean-data`; `scripts/generate-test-data.sh` generates dumps inline from `fixture-manifest.sh` |
| `data/ct/`, `data/mr/`, `data/cr/` | Generated | No | Synthetic DICOM written on first `./pacs.sh up` |
| `data/dicom-output/`, `data/received/` | Generated | No | Test runtime artifacts |

### Test-data manifest (single source of truth)

The identity of the synthetic dataset — the OID root, every study/series UID,
the expected instance counts, and the patient demographics — lives in one file:
`scripts/fixture-manifest.sh`. Both the generator (`scripts/generate-test-data.sh`)
and the test scripts (via `tests/test-helpers.sh`) source it, so no magic UID or
count is duplicated where it could drift out of sync.

**Pointing the suite at an external (non-DCMTK) PACS.** Every query key and
assertion reads from the manifest, so you can validate a third-party archive
without editing a test:

1. Set `OID_ROOT` to a value that will not collide with the target's data
   (e.g. `OID_ROOT=1.2.3.myorg.test`).
2. Generate the dataset (`scripts/generate-test-data.sh`) and load it into the
   target PACS with `storescu`.
3. Point the test scripts at the target via the `PACS_HOST` / `PACS_PORT` /
   `PACS_AE_TITLE` environment variables and run them — the assertions follow
   `OID_ROOT` automatically.

To regenerate test data, remove the generated directories and restart:

```bash
./pacs.sh clean-data            # remove only generated artifacts
docker compose restart test-client
```

`./pacs.sh clean-data --dry-run` prints the paths it would remove without
touching the filesystem. Source fixtures in `data/dicom-templates/` are
always preserved.

### Synthetic PixelData (optional)

By default, generated files carry only metadata (Patient/Study/Series/Image/SOP modules)
— enough to exercise the DICOM **network layer** (C-STORE, C-FIND, C-MOVE) but not
the **image pipeline** (decode, window/level, render). To make the synthetic files
usable by viewers and rendering pipelines, set `GENERATE_PIXEL_DATA=true`.
The PACS and the test-client each generate their own copy (the test-client
writes to the bind-mounted `data/`), so both must be recreated:

```bash
# Re-generate the synthetic data with PixelData embedded
GENERATE_PIXEL_DATA=true docker compose up -d --wait
```

Compose recreates `pacs-server` and `test-client` because their settings
changed, and the generator writes the data again because the existing files
were made without PixelData (see below). A prefix applies to that one command;
to keep the setting, put `GENERATE_PIXEL_DATA=true` in `.env` instead.

When enabled, every CT/MR/CR instance gains a **modality-realistic** Image Pixel
Module (`Rows`, `Columns`, `BitsAllocated`, `BitsStored`, `HighBit`,
`PixelRepresentation`, `SamplesPerPixel`, `PhotometricInterpretation`), a
modality-appropriate display window, and a deterministic synthetic
`(7FE0,0010) OW` buffer:

| Modality | Rows × Cols (conservative) | Rows × Cols (realistic) | BitsStored | PixelRep | Pattern | Extras |
|----------|---------------------------|--------------------------|------------|----------|---------|--------|
| CT       | 128 × 128                 | 512 × 512                | 16         | 1 (signed)   | 7-band signed Hounsfield ramp (-1000..1000)        | RescaleIntercept 0, RescaleSlope 1.0 (stored value = HU), RescaleType HU, W/L 400/40 |
| MR       | 128 × 128                 | 256 × 256                | 12         | 0 (unsigned) | 4-band intensity ramp (CSF .. fat)                  | W/L 4096/2048                            |
| CR       | 224 × 224                 | 1024 × 1024              | 14         | 0 (unsigned) | Chest silhouette (thorax + lung fields + spine)     | W/L 16383/8192, PresentationLUTShape=IDENTITY |

Switch profile or override individual modalities via env vars:

```bash
# Switch all three modalities to realistic dimensions
PIXEL_DATA_PROFILE=realistic GENERATE_PIXEL_DATA=true \
    docker compose up -d --wait

# Override one modality (e.g. CR) without touching the others
GENERATE_PIXEL_DATA=true CR_PIXEL_ROWS=512 CR_PIXEL_COLS=512 \
    docker compose up -d --wait
```

Verify with `dcmdump`:

```bash
docker compose exec test-client dcmdump /dicom/testdata/ct/ct_pat001_1.dcm | grep -E 'PixelData|Rows|Columns'
```

A smoke test that runs `dcm2pnm` against a generated file is included as
`tests/test-pixeldata.sh` (auto-skipped when `GENERATE_PIXEL_DATA` is unset).
For CT it also checks that the bands display as -1000..1000 HU after the
Rescale tags are applied, both on the first row of stored values and through
DCMTK's modality transform.
Run it through the `pacs.sh` CLI once the stack runs with PixelData embedded.
The suite reads `GENERATE_PIXEL_DATA` and the PixelData sizes from the
test-client's environment, which `pacs.sh test` does not change, so set them
on the `up` command or in `.env`, not in front of `./pacs.sh test`:

```bash
# Conservative profile (default)
GENERATE_PIXEL_DATA=true docker compose up -d --wait
./pacs.sh test pixeldata

# Same with the realistic profile (larger frames, higher memory/CPU)
PIXEL_DATA_PROFILE=realistic GENERATE_PIXEL_DATA=true \
    docker compose up -d --wait
./pacs.sh test pixeldata
```

When the test-client runs without `GENERATE_PIXEL_DATA=true`,
`./pacs.sh test pixeldata` prints a `[SKIP]` line and exits 0 — useful for
confirming the CLI wiring without regenerating any data. CI exercises both the
`conservative` profile and the `realistic` profile (with `PIXEL_RANGE_CHECK=true`
and full C-GET PixelData SHA-256 verification across all 13 instances).

The generator reuses existing data only when its own `ct/`, `mr/` and `cr/`
folders have exact manifest counts and all 13 manifest files are non-empty and
match the current `GENERATE_PIXEL_DATA`, PixelData sizes and `OID_ROOT`;
otherwise it removes stale `.dcm` files inside `ct/`, `mr/`, and `cr/` and
writes them again, so switching
these settings needs no manual wipe, even after `docker compose down -v`,
which leaves the bind-mounted `data/` in place. Other files under `data/` are
left alone and do not affect it. `tests/test-generator-reuse.sh` checks this
in CI (including middle-file truncation and stray managed-dir files).
`pacs-server` sweeps 0-byte crash-orphan `.dcm` files at startup, seeds its own
fixtures inside `<storage>/<AE_TITLE>/seed`, and writes a `sig=<sha256>` hash to
`<storage>/<AE_TITLE>/.indexed` so changing fixture settings purges old seed
files and `index.dat` before regenerating and re-indexing; `generate-worklist.sh`
mirrors this with `<WLM_DATA_DIR>/<AE>/.worklist.sig` while refreshing `lockfile`
unconditionally.

> **Note:** On first startup `pacs-server` writes `sig=<sha256>` into
> `<storage>/<AE_TITLE>/.indexed` to skip redundant `dcmqridx` runs across
> restarts, while 0-byte `.indexed` markers written by `touch` during host
> storage wipes (`pacs.sh clean_pacs_storage` / `wipe-pacs-storage`) keep the
> archive empty. See [docs/06_dcmqridx_behavior.md](06_dcmqridx_behavior.md)
> for details on the underlying `dcmqridx` semantics.

Additional CI guardrails:
- `scripts/test-negative-verdicts.sh` injects negative mutations on a live
  stack to verify restricted-mode rejection fails against permissive `ANY`
  templates, unused-port checks fail against open ports, unknown Called AE
  rejections fail zero-match C-FIND/MWL/C-MOVE verdicts, `test-all.sh`
  rejects empty `0/0/0` suites while reporting skip-only suites as `[SKIP]`,
  and `scripts/wait-for-pacs.sh` fails closed when `TLS_ENABLED=true` with
  missing client certificates (never downgrading to cleartext).
- `restricted-mode` runs both negative AE rejections (`tests/test-restricted-mode.sh`),
  `wait-for-pacs.sh` Calling-AE (`-aet`) verification, and positive whitelisted
  workflows (`test-store`, `test-find`, `test-move`, `test-get`) under
  `docker-compose.restricted.yml`.

## Independent TLS runtime check

`tests/test-tls-runtime.sh` runs a temporary `storescp +tls` on container-local
port 21114 (`TLS_RUNTIME_PORT` can override it). It creates certificates with
an ephemeral CA via `gen-certs.sh` (verifying `ca-key.pem` never persists,
split-dir key isolation, idempotency, legacy `ca-key.pem` purge, and
`TLS_SERVER_SAN` regeneration), verifies authenticated C-ECHO, verifies
C-STORE with exact SOP UID/metadata/full PixelData comparison, rejects
plaintext and untrusted client certs, and confirms that TLS remains usable
after those rejections. Commands are bounded by timeouts; the listener is
always stopped and `/tmp/tls-runtime-*` evidence is retained. An occupied port
fails safely.

```bash
docker compose run --rm --no-deps -e ROLE=custom \
    -e GENERATE_TEST_DATA=false test-client /tests/test-tls-runtime.sh
```

The independent CI job builds only the test client and starts no PACS
services. No Compose profile or published TLS receiver port is added: this
listener exists only for the test and does not need an external endpoint.
The PACS overlay has its own TLS check (`tests/test-tls.sh`).

## C-GET retrieval

`./pacs.sh test get` runs `tests/test-get.sh`. It retrieves each CT, MR, and CR
study, the MR T1 `SERIES` slice, a single CR `IMAGE` instance, and a
nonexistent zero-match study with `getscu` into fresh directories, requires final
DIMSE Success, checks exact instance counts against `fixture-manifest.sh`, and
compares every SOP UID, selected metadata field, and full PixelData against
the source fixtures.
Evidence remains under `/tmp/c-get-*` for the latest run (prior `/tmp/c-get-*`
directories are pruned at suite start to bound `/tmp` tmpfs usage, and each run
uses a fresh directory so prior files cannot satisfy a failed retrieval).

C-GET carries the storage sub-operations over the requesting association; it
needs no C-MOVE destination entry or separate receiver listener. The suite is
part of `test-all.sh` and the isolation CI matrix, and seeds an empty PACS
when run alone. Metadata-only fixtures are supported; enabling
`GENERATE_PIXEL_DATA=true` also verifies complete image payloads.

In addition, `tests/test-find.sh` covers both Patient Root (`-P`) and Study
Root (`-S`) across `PATIENT`/`STUDY`/`SERIES`/`IMAGE` levels, `?` single-char
wildcards, `AccessionNumber`, and open-ended date ranges (`20240201-`),
`tests/test-worklist.sh` covers Modality Worklist (`wlmscpfs`) universal,
`Modality`, `ScheduledStationAETitle`, SPS `ScheduledProcedureStepStartDate`
closed range, `PatientName` wildcard, `AccessionNumber`, and zero-match queries,
while `tests/test-move.sh` covers `STUDY`/`SERIES`/`IMAGE` C-MOVE retrieval and
`MoveDestinationUnknown` rejection.

## Deep protocol and capability coverage

`./pacs.sh test protocol-coverage` (implemented in
`tests/test-protocol-coverage.sh`, wired into `test-all.sh`, isolated CI
matrix, and mTLS `test-tls-serving`) tests extended DICOM protocol
interoperability in disjoint `${OID_ROOT}.70.*` studies (running `C-ECHO`,
`C-STORE`, `C-FIND`, and `C-GET` over mTLS `-rc` when `TLS_ENABLED=true` while
skipping cleartext-only `movescu` checks):

- **RGB Secondary Capture**: 8-bit `SamplesPerPixel=3` `RGB` image rendered
  via `dcm2pnm` (`P6`), archived, queried, retrieved with `getscu`, and checked
  for byte-identical PixelData SHA-256.
- **Multi-frame Ultrasound**: 4-frame `UltrasoundMultiframeImageStorage` verified
  with `dcm2pnm +F`, C-STORE, C-FIND, C-MOVE, and C-GET byte-for-byte PixelData.
- **Structured Report**: `BasicTextSRStorage` container/text object without
  PixelData verified end-to-end across store, SERIES `Modality=SR` query,
  C-MOVE, and C-GET.
- **Encapsulated PDF**: `EncapsulatedPDFStorage` (`1.2.840.10008.5.1.4.1.1.104.1`)
  with `application/pdf` payload verified across C-STORE, `Modality=DOC` query,
  C-MOVE, C-GET, and `dcm2pdf` byte-for-byte SHA-256 verification.
- **UTF-8 character set (`ISO_IR 192`)**: Korean Hangul and Latin umlaut strings
  preserved across `dump2dcm`, C-STORE, C-FIND response & Hangul query matching
  (positive + negative wildcard), and C-GET.
- **Private tags & PDU fragmentation**: custom private creator/data elements
  and `128x128` round-trips with `--max-pdu 4096`.
- **List-of-UID, DA/TM ranges & `C-FIND-CANCEL`**: `\`-delimited multi-UID
  queries, `PatientBirthDate` / `StudyTime` closed range matching, and early
  query cancellation via `findscu --cancel 1` (`FE00`).
- **Patient Root (`-P`) C-GET, negative rejections, duplicate overwrite, burst concurrency & storage quota boundaries**:
  retrieves `PROTO_RGB` via Patient Root `-P` `C-GET`, rejects unsupported
  compressed transfer syntaxes, unrecognized SOP Class UIDs, and invalid
  `QueryRetrieveLevel=INVALID_LEVEL`, verifies duplicate `SOPInstanceUID` overwrite
  semantics, exercises a 12-association concurrent `C-ECHO` + `C-FIND` burst
  within `MAX_ASSOCIATIONS=16`, and verifies `AETable` storage quota enforcement
  (`MaxStudies=2` FIFO oldest-study eviction and `MaxBytesPerStudy=16kb`
  `0xA700` `OutOfResources` refusal preserving existing studies) on an ephemeral
  container-local `dcmqrscp`.
