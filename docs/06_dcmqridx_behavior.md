---
doc_id: "DCM-GUID-002"
doc_title: "dcmqridx Idempotency Behavior"
doc_version: "1.0.0"
doc_date: "2026-12-21"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# dcmqridx Idempotency Behavior

> Investigation of `dcmqridx` index registration semantics on repeated invocations
> with the same SOP Instance UIDs (relevant to container restart scenarios).
>
> Related issue: `kcenon/dcmtk-docker#5`

## Summary

When `dcmqridx` is run multiple times on the same DICOM dataset (same SOP
Instance UIDs), the resulting `index.dat` file does **not** grow unboundedly,
and duplicate logical entries are **not** created. DCMTK detects existing SOP
Instance UIDs and reuses the corresponding record slots in `index.dat`.

This means re-running `dcmqridx` across container restarts is functionally safe
with respect to index integrity. However, it still performs unnecessary I/O
work proportional to the test dataset size on every container start.

## Source-level Evidence

The relevant code path in DCMTK (verified against the upstream `master` branch
of `DCMTK/dcmtk`):

1. `dcmqridx.cc` invokes `DcmQueryRetrieveIndexDatabaseHandle::storeRequest()`
   for each input DICOM file.

   Source: `dcmqrdb/apps/dcmqridx.cc` — call site:
   `hdl.storeRequest(sclass, sinst, opt_imageFile, &status, opt_isNewFlag);`

2. `storeRequest()` (in `dcmqrdb/libsrc/dcmqrdbi.cc`) calls
   `removeDuplicateImage(SOPInstanceUID, StudyInstanceUID, pStudyDesc, newImageFileName)`
   before adding the new record. This function searches existing index records
   for a matching SOP Instance UID and, if found:
   - removes the previous idx record (via `DB_IdxRemove`),
   - conditionally deletes the previous image file only if its path differs
     from the file being re-registered, and
   - updates study metadata (image count, study size).

3. `DB_IdxRemove(idx)` does **not** truncate `index.dat`. It overwrites the
   record at its current offset with a blank record (`filename[0] = '\0'`).
   The DCMTK comment in source explicitly states:

   > "Just put a record with filename == ''"

   Subsequent calls to `DB_IdxAdd` reuse these tombstoned slots:

   > "A place is free if filename is empty"

### Implications

| Aspect | Behavior on re-indexing same SOP Instance UIDs |
|--------|------------------------------------------------|
| Logical duplicates in index | None — the previous record is removed first. |
| `index.dat` file size | Does not grow per re-run; tombstone slots are reused. |
| Image files on disk | Preserved when re-registered with the same path. |
| CPU / I/O cost | Linear in dataset size; runs every time on each invocation. |
| Behavior across DCMTK versions | Verified against current upstream; may change in the future. |

## Reference Sources

- DCMTK upstream repository (verified against `master` at investigation time):
  `https://github.com/DCMTK/dcmtk`
- `dcmqrdb/apps/dcmqridx.cc` — entry point for the `dcmqridx` tool
- `dcmqrdb/libsrc/dcmqrdbi.cc` — `storeRequest`, `removeDuplicateImage`,
  `DB_IdxRemove`, `DB_IdxAdd`
- DCMTK Q/R database documentation:
  `https://support.dcmtk.org/docs/classDcmQueryRetrieveIndexDatabaseHandle.html`

## Operational Decision

Despite `dcmqridx` being effectively idempotent with respect to `index.dat`
growth and logical entry uniqueness, `scripts/pacs-storage-recovery.sh`
(sourced by `scripts/entrypoint.sh`) performs a single-pass O(1) Perl Part 10
startup sweep, collision-safe quarantine, and `index.dat` integrity
reconciliation on every PACS container start, seeds synthetic fixtures into
`${STORAGE_DIR}/${AE_TITLE}/seed` inside `pacs-data` (keeping the container
root filesystem read-only), and applies a signature-aware guard at
`${STORAGE_DIR}/${AE_TITLE}/.indexed`:

- **Pre-startup O(1) recursive orphan & header sweep (`sweep_pacs_storage`)**:
  before running `dcmqridx` or `dcmqrscp`, a single pure-`perl-base` pass
  recursively inspects `*.dcm` files across `${STORAGE_DIR}/${AE_TITLE}` and
  subdirectories such as `seed/` (skipping `.corrupt/` and symlinks), deletes
  0-byte crash orphans, and quarantines non-zero `*.dcm` files missing the
  128-byte preamble plus `DICM` Part 10 magic (`< 132` bytes or bad magic) into
  `${STORAGE_DIR}/${AE_TITLE}/.corrupt/`. When a `.corrupt/<name>.corrupt`
  file already exists, `quarantine_corrupt_dcm` writes a timestamped
  `<name>.<epoch>.<n>.corrupt` sibling instead of overwriting prior evidence
  (non-`.dcm` suffix ensures re-indexing and manifest checks skip quarantined
  blobs). Any damage detected under `seed/` sets `PACS_SEED_DAMAGED=1`.
- **Signature & damage-gated skip**: after initial registration, `.indexed`
  atomically records (`mktemp` + `mv -f`, preventing an `O_TRUNC` 0-byte crash
  window) `sig=<sha256>` computed from `OID_ROOT`, `GENERATE_PIXEL_DATA`,
  `PIXEL_DATA_PROFILE`, and per-modality `{CT,MR,CR}_PIXEL_{ROWS,COLS}`
  overrides. On subsequent starts with identical settings (`cat .indexed`
  matches `sig=<current>`), seed regeneration is skipped unless
  `sweep_pacs_storage` detected actual corruption under `seed/`
  (`PACS_SEED_DAMAGED=1`); normal C-STORE updates with matching SOP Instance
  UIDs legitimately unlink superseded `seed/` copies via DCMTK's
  `removeDuplicateImage()`, so fewer than 13 files under `seed/` alone does not
  trigger regeneration.
- **Automatic `index.dat` reconciliation (`reconcile_pacs_index`)**: on every
  startup where a full seed rebuild did not already rebuild `index.dat`
  (including normal restarts of both `pacs-server` and `pacs-server-2`),
  `reconcile_pacs_index` compares sorted disk `.dcm` paths (excluding
  `.corrupt/`) against `dcmqridx -p "${ae_dir}"` `Filename:` records and checks
  for `RECORDS IN THIS INDEXFILE:` plus post-quarantine state
  (`PACS_QUARANTINED_COUNT > 0` or `PACS_SEED_DAMAGED != 0`). Any missing/zero-byte
  `index.dat`, corrupt header, truncated record, or disk/index filename drift
  automatically triggers `rebuild_pacs_index` (`rm -f index.dat`, recursive
  `dcmdump -q` body validation across all non-`.corrupt/` `*.dcm` files with
  quarantine on failure, automatic `seed/` self-healing when
  `GENERATE_TEST_DATA=true`, and `dcmqridx` re-indexing ordered with `seed/`
  files first and depth-1 stored files second so newer C-STORE replacements
  always supersede regenerated seed defaults).
- **Clean rebuild on settings change**: when `sig=` changes (`current_sig` is
  non-empty and differs from `sig`), `${STORAGE_DIR}/${AE_TITLE}/seed` is
  removed cleanly before regenerating seed fixtures and running
  `rebuild_pacs_index`, preserving healthy external/custom stored instances.
- **Fail-fast indexing**: if `generate-test-data.sh` yields zero `.dcm` files
  or `dcmqridx` exits non-zero, `entrypoint.sh` logs the captured error output
  and exits non-zero instead of leaving `.indexed` updated.
- **Intentional empty wipe**: a **0-byte** `.indexed` file created with
  `touch` (used by `pacs.sh clean_pacs_storage` and
  `.github/actions/wipe-pacs-storage`) is treated as an intentional wipe marker
  so restarts keep storage empty without re-seeding.
- **Worklist signature parity**: `generate-worklist.sh` mirrors this model
  with atomic `<WLM_DATA_DIR>/<AE>/.worklist.sig` (`mktemp` + `mv -f`),
  refreshing `lockfile` unconditionally and regenerating `wl_pat*.wl` whenever
  `OID_ROOT` or worklist attributes change or any of the three expected files is
  missing/empty.

### Rationale and recovery boundaries

1. **Avoids redundant I/O** on every container restart while keeping `pacs-server`
   decoupled from host-mounted `./data` and avoiding O(N) subprocess spawns
   during startup header sweeps.
2. **Detects setting changes and index drift automatically** across
   `GENERATE_PIXEL_DATA`, `PIXEL_DATA_PROFILE`, `OID_ROOT`, `WLM_STATION_AE`,
   and unexpected `index.dat` corruption or truncation while preserving healthy
   external studies and honoring host-side empty wipes.
3. **Explicit, observable recovery scope** — inspecting `.indexed`, `.corrupt/`,
   and `.worklist.sig` immediately shows stored/quarantined state, while
   recognizing DCMTK's underlying boundary: `index.dat` itself uses file locking
   without a WAL during live writes, so mid-write power loss can corrupt an
   in-flight record, and startup reconciliation detects corruption, truncation,
   or filename drift via `dcmqridx -p` and automatically rebuilds `index.dat`
   from all healthy `.dcm` objects on disk.
