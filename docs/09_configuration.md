---
doc_id: "DCM-GUID-004"
doc_title: "Configuration"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# Configuration

Part of the dcmtk-docker documentation; start from the [README](../README.md).

## Environment Variables

Copy the `env.default` template to `.env` and edit it. Compose interpolates
shell variables first, then `.env`, then the defaults in `docker-compose.yml`.
It does not read `env.default` directly:

```bash
cp env.default .env
```

| Variable | Default | Description |
|----------|---------|-------------|
| `PACS_USE_GHCR` | `false` | When `true`, `./pacs.sh up` automatically applies `docker-compose.ghcr.yml` with `--no-build` (overridden by explicit `--build`) |
| `PACS_GHCR_IMAGE` | `ghcr.io/kcenon/dcmtk-docker` | Container image repository used by `docker-compose.ghcr.yml` and `docker-compose.standalone.yml` |
| `PACS_IMAGE_TAG` | `v0.9.0` | OCI image tag used by `docker-compose.ghcr.yml` and `docker-compose.standalone.yml` |
| `PACS_PULL_POLICY` | `missing` | Docker Compose `pull_policy` (`missing`, `always`, `never`) for prebuilt image files |
| `PACS1_AE_TITLE` | `DCMTK_PACS` | Primary PACS AE Title |
| `PACS1_HOST_PORT` | `11112` | Primary PACS host port |
| `PACS2_AE_TITLE` | `DCMTK_PAC2` | Secondary PACS AE Title |
| `PACS2_HOST_PORT` | `11113` | Secondary PACS host port |
| `STORESCP_AE_TITLE` | `STORE_SCP` | Store SCP receiver AE Title |
| `STORESCP_HOST_PORT` | `11114` | Store SCP receiver host port |
| `WLM_AE_TITLE` | `DCMTK_WLM` | Modality Worklist SCP AE Title |
| `WLM_HOST_PORT` | `11115` | Modality Worklist SCP host port |
| `WLM_STATION_AE` | `MODALITY01` | Scheduled Station AE Title `(0040,0001)` written into the generated worklist items |
| `TEST_SCU_AE_TITLE` | `TEST_SCU` | Test client AE Title |
| `PACS_BIND_ADDR` | `127.0.0.1` | Host interface the published ports bind to (loopback by default; set `0.0.0.0` explicitly only on a trusted isolated network; see Security Notes) |
| `DICOM_PORT` | `11112` | Shared internal DICOM port for both PACS, receiver, worklist, healthchecks, and test-client peers |
| `DICOM_TRANSFER_SYNTAX` | `uncompressed` | Incoming PACS/receiver preset: `uncompressed`, `jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, or `deflated` |
| `DICOM_MOVE_TRANSFER_SYNTAX` | `uncompressed` | Separate outgoing C-MOVE preset; see [mixed-data limits](#lossless-transfer-syntax-presets) |
| `MAX_PDU_SIZE` | `16384` | Maximum PDU size (bytes) |
| `MAX_ASSOCIATIONS` | `16` | Maximum concurrent associations |
| `MAX_STUDIES` | `200` | Maximum studies per storage area |
| `MAX_BYTES_PER_STUDY` | `1024mb` | Maximum bytes per study |
| `LOG_LEVEL` | `info` | Log level: debug, info, warn, error |
| `DICOM_MEM_LIMIT` | `512m` | Memory limit (`mem_limit`) for each service container |
| `DICOM_CPUS` | `1.0` | CPU limit (`cpus`) for each service container |
| `EXTRA_PEERS` | (empty) | Ad-hoc C-MOVE destinations for both PACS servers, space-separated `name=AE:host:port`; `./pacs.sh add-peer` appends to it in `.env` |
| `EXTRA_PEERS_ALLOW_INBOUND` | `false` | When `true`, also appends `EXTRA_PEERS` names to the inbound `all_peers` whitelist; default `false` keeps ad-hoc peers outbound-only |
| `EXTRA_PEERS_STRICT` | `true` | Fail container startup on malformed, duplicate, or colliding `EXTRA_PEERS` entries (`false` skips invalid entries with a warning in standalone CLI use) |
| `HOST_UID` / `HOST_GID` | `10001` / `10001` | UID/GID used by non-root `test-client` (plus supplementary group `10001`); `./pacs.sh` exports the caller's UID/GID automatically on Linux/macOS |
| `GENERATE_TEST_DATA` | `true` | Generate synthetic data on startup |
| `GENERATE_PIXEL_DATA` | `false` | Embed modality-realistic synthetic PixelData in generated files |
| `PIXEL_DATA_PROFILE` | `conservative` | `conservative` (CT 128, MR 128, CR 224) or `realistic` (CT 512, MR 256, CR 1024) |
| `CT_PIXEL_ROWS` / `CT_PIXEL_COLS` | (profile default) | Override CT dimensions independently of the profile |
| `MR_PIXEL_ROWS` / `MR_PIXEL_COLS` | (profile default) | Override MR dimensions independently of the profile |
| `CR_PIXEL_ROWS` / `CR_PIXEL_COLS` | (profile default) | Override CR dimensions independently of the profile |
| `OID_ROOT` | `1.2.826.0.1.3680043.8.499` | OID root for test UIDs |

## Internal and published ports

`DICOM_PORT` changes the listener port inside every managed SCP container and
the ports used for inter-container queries and C-MOVE routing. For example:

```bash
DICOM_PORT=12012 docker compose up -d --wait
```

The published host ports remain `PACS1_HOST_PORT`, `PACS2_HOST_PORT`,
`STORESCP_HOST_PORT`, and `WLM_HOST_PORT` (defaults 11112 through 11115).
Thus primary host port 11112 maps to container port 12012 in this example.
Persist the setting in `.env` for subsequent commands. The restricted and TLS
overlays inherit the same internal port. `EXPOSE 11112` in the Dockerfile is
default metadata; it does not restrict the configured listener or publishing.
Ports in explicitly supplied `EXTRA_PEERS` destinations and manually written
production configurations remain the operator's responsibility.

## dcmqrscp Configuration

The PACS servers use `dcmqrscp.cfg` templates in `config/`. Templates use `${VARIABLE}`
placeholders processed by `envsubst` at container startup.

- `config/dcmqrscp-primary.cfg.template` — Primary PACS config
- `config/dcmqrscp-secondary.cfg.template` — Secondary PACS config

Key sections:
- **HostTable**: Defines known peers for C-MOVE destination routing
- **AETable**: Defines storage areas, access mode, and capacity limits
- **Global**: Network port, PDU size, max associations

## Image and package version policy

The Dockerfile pins the multi-architecture `debian:trixie-slim` manifest
by digest. The default `DCMTK_PACKAGE_VERSION=3.6.9-*` accepts the newest
available Debian revision of DCMTK 3.6.9, including security updates, without
silently switching to a new upstream release. This avoids builds breaking
when Debian removes a superseded exact revision (#103).

The PACS patch is built from the authenticated Debian source package whose
version exactly matches the installed `dcmtk` and `libdcmtk-dev` packages.
The selected package revision is recorded in
`/usr/share/doc/dcmtk/package-version.txt`, and the `dcmtk-docker` release
version is stamped in `/usr/share/doc/dcmtk/dcmtk-docker-version.txt`.
CI verifies TLS and codec capabilities and reruns the runtime suites.
Refresh the base digest deliberately and review these checks on each update.

For a specific still-published Debian revision, build with
`docker build --build-arg DCMTK_PACKAGE_VERSION=3.6.9-5+deb13u3 .`.
The default policy is not byte-for-byte reproducible: apt security revisions
and dependencies can change. Retain the built image by digest for deployment
reproducibility; an exact apt version alone cannot guarantee later rebuilds.

## Lossless transfer syntax presets

`DICOM_TRANSFER_SYNTAX` defaults to `uncompressed`. Opt into `jpeg-lossless`,
`jpeg-ls-lossless`, `rle-lossless`, or `deflated` for PACS incoming preferences
and receiver preferences. `DICOM_MOVE_TRANSFER_SYNTAX` has the same choices and separately
controls PACS outgoing C-MOVE proposals; its default is also `uncompressed`.
Recreate services after changing `.env`.

The [transfer syntax suite](08_test_suite.md#transfer-syntax-compatibility)
requires `GENERATE_PIXEL_DATA=true` for compressed cases. It checks the stored
encoding and decoded content, plus compressed C-MOVE when both variables match.
DCMTK 3.6.9's PACS does not transcode PixelData: compressed outgoing preferences
are for retrievals with matching stored encodings, not mixed studies requiring
conversion. The defaults preserve existing behavior. These presets do not add
JPEG 2000 codecs or multiple simultaneous compressed preferences.
