---
doc_id: "DCM-SECU-001"
doc_title: "Security Notes"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "SECU"
---

# Security Notes

Part of the dcmtk-docker documentation; start from the [README](../README.md).

**The default configuration shipped in this repository is intended for
isolated test environments only and is NOT safe for production use.**

## Default behavior: `ANY` Peers

Both `config/dcmqrscp-primary.cfg.template` and
`config/dcmqrscp-secondary.cfg.template` set the AETable Peers field to
`ANY`:

```
AETable BEGIN
  ${AE_TITLE}  ${STORAGE_DIR}/${AE_TITLE}  RW  (...)  ANY
AETable END
```

`ANY` instructs `dcmqrscp` to accept associations from **any** DICOM SCU
on the network without verifying the Calling AE Title. This is convenient
for local integration testing but exposes the PACS to:

- Unauthenticated C-STORE from arbitrary peers (data poisoning, malware
  delivery via DICOM payloads).
- Unauthenticated C-FIND / C-MOVE that may exfiltrate PHI (Protected
  Health Information).

## Peer whitelist alternative

For any deployment that touches a non-isolated network, replace `ANY`
with a `HostTable` + `all_peers` whitelist that names exactly which AE
Titles are allowed to connect. A complete, annotated example is provided
at:

```
config/dcmqrscp-production.cfg.example
```

That file:

1. Lists each modality / viewer / archive explicitly in `HostTable`.
2. Aggregates them under a symbolic name (`all_peers`).
3. References that name in the `AETable` Peers field instead of `ANY`.

## Additional hardening

Container and CI security defaults applied in this repository:

- **Non-root & read-only root filesystems across all five services**: The four
  SCP services (`pacs-server`, `pacs-server-2`, `storescp-receiver`,
  `mwl-server`) run as `10001:10001` (`pacs`), and `test-client` runs as
  `${HOST_UID:-10001}:${HOST_GID:-10001}` with supplementary group `10001`
  (automatically exported by `./pacs.sh`). All five containers drop all Linux
  capabilities (`cap_drop: [ALL]`), set `no-new-privileges:true`, mount
  `read_only: true` root filesystems with `nosuid,nodev,noexec` `/tmp` tmpfs, and
  enforce memory/CPU limits. In `Dockerfile`, `/etc/dcmtk` templates stay
  `root:root` (`0755`/`0644`) and `/usr/bin/dcmqrscp` symlinks to the patched
  `/usr/local/bin/dcmqrscp`.
- **Restricted template substitution & peer validation**: `scripts/entrypoint.sh`
  limits `envsubst` to the 11 documented config variables, sets `/tmp/dcmqrscp.cfg`
  mode to `0600`, and aborts on unexpanded placeholders. `scripts/inject-extra-peers.sh`
  and `pacs.sh add-peer` reject reserved HostTable names (`all_peers`, `pacs1`,
  `pacs2`, `test_client`, `store_scp`), duplicates, >16-character AE titles,
  malformed hosts, and out-of-range ports. By default, `EXTRA_PEERS` adds
  outbound C-MOVE targets only without widening inbound `all_peers`
  (`EXTRA_PEERS_ALLOW_INBOUND=false`), and container startup enforces
  `EXTRA_PEERS_STRICT=true`.
- **Supply chain & vulnerability scanning**: `Dockerfile` pins
  `debian:trixie-slim` by digest and applies apt upgrades; repository GitHub
  Actions policy restricts external actions to `allowed_actions: selected` plus
  `sha_pinning_required: true` (enforced via `.github/workflows/static-analysis.yml`
  alongside composite-action ShellCheck),
  `doc-audit.yml` hash-pins Python dependencies (`--require-hashes`),
  `.github/actions/verify-image-hygiene` checks non-root UID/GID, symlinks,
  excluded host scripts, and `dpkg-manifest-<arch>.txt`, native `amd64` +
  `arm64` Trivy `CRITICAL`/`HIGH` scans (visibility + fixable gates across PR
  CI, `main` pushes, release tags, and weekly `security-scan.yml`) upload SPDX
  SBOMs and publish `CRITICAL,HIGH`-filtered SARIF findings
  (`limit-severities-for-sarif: true`) to GitHub Code Scanning, `release-image.yml`
  gates `v*` tag pushes via `verify-tag` (`VERSION`/`CHANGELOG.md`/`origin/main`
  ancestry, paired with the immutable `Protect release tags` ruleset), and tagged
  releases publish signed provenance and per-arch SPDX SBOM attestations via
  `actions/attest`. See
  [SECURITY.md](../SECURITY.md#upstream-unfixed-cve-triage) for unfixed
  upstream CVE triage policy.

For any deployment beyond an isolated test network, also apply:

- **Network isolation**: Run `dcmqrscp` behind a firewall or on a private
  VLAN. DICOM is not encrypted by default.
- **TLS**: The image includes DCMTK 3.6.9 with OpenSSL. Enable
  `docker-compose.tls.yml` for incoming mTLS associations (`+tls` / `+cf` / `-rc`
  with X.509 v3 SAN/KU/EKU certificates synchronized via `flock`; the ephemeral
  CA private key is destroyed immediately after signing and never persisted to
  `tls-certs` or `tls-client-certs`, `gen-certs.sh` installs every PEM and
  `.san.sig` file atomically via same-volume `mktemp` + `chmod` + `mv -f`,
  `0600` `server-key.pem` stays in `tls-certs`, and `test-client` mounts only
  `tls-client-certs` with a `0640` client key). All three TLS SCPs intentionally
  share a single test-harness PKI volume boundary (`tls-certs` /
  `tls-client-certs`); replace with per-service externally issued certificates
  for production. `scripts/gen-certs.sh` validates both `DNS:` and `IP Address:`
  SANs (supporting IP-only `TLS_SERVER_SAN` values without redundant
  regeneration) and regenerates certificates automatically if near expiry, on
  `TLS_SERVER_SAN` changes, or if legacy `ca-key.pem` is detected. PACS
  containers use `/usr/local/bin/healthcheck-pacs.sh`, which enforces
  delimiter-anchored hostname/IP verification (`-verify_hostname localhost` or
  `-verify_ip 127.0.0.1` alongside `-verify_return_error`) under mTLS and
  preserves `pacs-server`'s `180s` `start_period`, so
  `-f docker-compose.restricted.yml` and `-f docker-compose.tls.yml` stack in
  either order without downgrading healthchecks, and `tests/test-tls.sh`
  verifies live `-verify_hostname` SAN matching against `pacs-server`,
  `pacs-server-2`, and `storescp-receiver`. Outgoing C-MOVE sub-associations,
  `movescu`, and `wlmscpfs` remain cleartext in DCMTK 3.6.9. Protect those paths
  with network isolation or a separately managed secure tunnel.
- **Audit logging**: Set `LOG_LEVEL=info` (or `debug` during incident
  triage) and forward `dcmqrscp` logs to a central log store. Alert on
  rejected associations.
- **Access reviews**: Periodically audit the HostTable; remove
  decommissioned peers and rotate AE Titles when needed.

## Restricting the published bind address

Published DICOM ports bind to loopback (`127.0.0.1`) by default so unauthenticated
test listeners are not exposed on LAN or public interfaces. Docker programs its
own iptables rules for published ports, which **bypass host-level firewalls such
as `ufw`**, so switching `PACS_BIND_ADDR` to `0.0.0.0` makes the stack reachable
from any network the host can see.

The `PACS_BIND_ADDR` environment variable controls the host interface
the four published ports bind to:

```
ports:
  - "${PACS_BIND_ADDR:-127.0.0.1}:${PACS1_HOST_PORT:-11112}:${DICOM_PORT:-11112}"
```

Keep the default `127.0.0.1` for local development and reach external hosts via a
TLS-terminating reverse proxy or SSH tunnel:

```bash
# Default in env.default / docker-compose.yml: loopback only
PACS_BIND_ADDR=127.0.0.1
```

If an isolated test network requires exposing ports on a non-loopback interface,
set `PACS_BIND_ADDR` explicitly in `.env` (for example to a private VLAN IP or
`0.0.0.0`) behind a firewall and/or TLS-terminating reverse proxy.

### Concurrency is bounded at the network boundary, not per-service

`storescp` (`storescp-receiver`) and `wlmscpfs` (`mwl-server`) are
single-process sequential receivers, and DCMTK provides no
concurrent-association cap flag for them — there is no per-service knob
to invent here. Bound their exposure with the network boundary above
(firewall / reverse proxy / restricted `PACS_BIND_ADDR`) rather than a
DCMTK option. `dcmqrscp` does cap concurrency via its existing
`MaxAssociations` setting (`MAX_ASSOCIATIONS`, default 16).

## Restricted AE whitelist profile (opt-in)

For test runs that need to exercise production-like access control
without leaving the repo, the project ships a second pair of dcmqrscp
config templates wired to the `all_peers` whitelist:

| Mode | Template (Primary) | Template (Secondary) | Peers field |
|------|--------------------|----------------------|-------------|
| `test` (default) | `dcmqrscp-primary.cfg.template` | `dcmqrscp-secondary.cfg.template` | `ANY` |
| `restricted` (opt-in) | `dcmqrscp-primary-restricted.cfg.template` | `dcmqrscp-secondary-restricted.cfg.template` | `all_peers` |

The `restricted` profile keeps the same HostTable entries used by the
test suite (`test_client`, `store_scp`, sibling PACS), so the default
test data path still works. Any Calling AE Title outside that list is
rejected at association setup.

### What restricted mode does NOT cover

Restricted mode is **not** a stack-wide authentication switch. It swaps
only the two `dcmqrscp` config templates, so it protects **only the
dcmqrscp query/retrieve entry** (the primary and secondary PACS
servers). The other DICOM-facing services remain unauthenticated in
**every** mode, including restricted:

- **`storescp-receiver`** accepts unauthenticated C-STORE from any peer.
  Its `--aetitle` flag sets the receiver's own Called AE Title; it is
  **not** a Calling-AE whitelist and does not restrict who may connect.
- **`mwl-server`** (`wlmscpfs`) accepts unauthenticated C-FIND from any
  peer and has no Calling-AE access control. A Modality Worklist query
  returns scheduled-procedure and patient demographic data (PHI), so any
  unauthenticated C-FIND can read the worklist.

If you need to restrict these services, place a network boundary in
front of them (firewall, private VLAN, or a TLS-terminating reverse
proxy that enforces peer identity). DCMTK's `storescp` and `wlmscpfs`
do not provide a built-in Calling-AE whitelist.

```bash
# Start the stack in restricted (whitelist) mode
docker compose -f docker-compose.yml -f docker-compose.restricted.yml up -d

# Run the negative tests that assert unknown callers are rejected
docker compose exec test-client bash /tests/test-restricted-mode.sh

# Return to the default (test) mode
docker compose down
docker compose up -d
```

Restricted mode is an opt-in compose override (see
`docker-compose.restricted.yml`). A fresh `./pacs.sh up` launches the default
`test` mode unless `COMPOSE_FILE` names the overlay. While restricted
containers exist, `./pacs.sh up`, `reset` and `add-peer` keep the restricted
overlay; see [Overlays and `pacs.sh`](05_usage_guide.md#overlays-and-pacssh).

The [independent TLS test](08_test_suite.md#independent-tls-runtime-check)
validates the image's certificate generator and OpenSSL/DCMTK transport
without the PACS overlay. Its temporary `storescp` has no published port and
is stopped on exit; it is a test endpoint, not a TLS deployment profile.
