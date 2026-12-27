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
growth and logical entry uniqueness, the entrypoint script sweeps 0-byte
crash-orphan `.dcm` files and invalid Part 10 objects at startup, seeds synthetic
fixtures into `${STORAGE_DIR}/${AE_TITLE}/seed` inside `pacs-data` (keeping the
container root filesystem read-only), and applies a signature-aware guard at
`${STORAGE_DIR}/${AE_TITLE}/.indexed`:

- **Pre-startup orphan & header quarantine**: before running `dcmqridx` or
  `dcmqrscp`, `start_pacs_server` scans `${STORAGE_DIR}/${AE_TITLE}` (depth 1),
  deletes 0-byte `*.dcm` crash orphans, and moves any depth-1 `*.dcm` file
  failing `dcmftest` into `${STORAGE_DIR}/${AE_TITLE}/.corrupt/*.corrupt` (with
  non-`.dcm` suffix so re-indexing and manifest checks skip quarantined blobs).
- **Signature skip**: after initial registration, `.indexed` records
  `sig=<sha256>` computed from `OID_ROOT`, `GENERATE_PIXEL_DATA`,
  `PIXEL_DATA_PROFILE`, and per-modality `{CT,MR,CR}_PIXEL_{ROWS,COLS}`
  overrides. On subsequent starts with identical settings (`cat .indexed`
  matches `sig=<current>`), generation and `dcmqridx` are skipped.
- **Clean rebuild & dataset quarantine on settings change**: when `sig=` changes
  (`current_sig` is non-empty and differs from `sig`),
  `${STORAGE_DIR}/${AE_TITLE}/seed` and `${STORAGE_DIR}/${AE_TITLE}/index.dat`
  are removed cleanly before regenerating seed fixtures. Prior to calling
  `dcmqridx`, remaining depth-1 `*.dcm` files are validated with `dcmdump -q`,
  quarantining unreadable or truncated DICOM bodies into `.corrupt/*.corrupt`
  while preserving healthy external/custom stored instances.
- **Fail-fast indexing**: if `generate-test-data.sh` yields zero `.dcm` files
  or `dcmqridx` exits non-zero, `entrypoint.sh` logs the captured error output
  and exits non-zero instead of leaving `.indexed` updated.
- **Intentional empty wipe**: a **0-byte** `.indexed` file created with
  `touch` (used by `pacs.sh clean_pacs_storage` and
  `.github/actions/wipe-pacs-storage`) is treated as an intentional wipe marker
  so restarts keep storage empty without re-seeding.
- **Worklist signature parity**: `generate-worklist.sh` mirrors this model
  with `<WLM_DATA_DIR>/<AE>/.worklist.sig`, refreshing `lockfile`
  unconditionally and regenerating `wl_pat*.wl` whenever `OID_ROOT` or
  worklist attributes change or any of the three expected files is missing/empty.

### Rationale and recovery boundaries

1. **Avoids redundant I/O** on every container restart while keeping `pacs-server`
   decoupled from host-mounted `./data`.
2. **Detects setting changes automatically** across `GENERATE_PIXEL_DATA`,
   `PIXEL_DATA_PROFILE`, `OID_ROOT`, and `WLM_STATION_AE` while preserving
   healthy external studies and honoring host-side empty wipes.
3. **Explicit, observable recovery scope** — inspecting `.indexed`, `.corrupt/`,
   and `.worklist.sig` immediately shows stored/quarantined state, while
   recognizing DCMTK's underlying boundary: `index.dat` itself uses file locking
   without a WAL, so startup sweeps delete 0-byte `.dcm` orphans, quarantine
   unparseable `.dcm` blobs to `.corrupt/*.corrupt`, and re-index clean objects on
   `sig` rebuilds, whereas direct corruption of `index.dat` without a `sig`
   rebuild requires a manual volume wipe.
