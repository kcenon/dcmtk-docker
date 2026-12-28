# Security Policy

## Supported Versions

Security fixes and container image updates are applied to the active release
line on `main` and integrated through `develop`:

| Version | Supported | Notes |
|---------|-----------|-------|
| `0.9.x` (latest on `main`) | Yes | Digest-pinned `debian:trixie-slim` with `dcmtk=3.6.9-*` security updates |
| `< 0.9.0` | No | Upgrade to the latest tagged release |

## Reporting a Vulnerability

Do **not** open a public GitHub issue for an unpatched security vulnerability.

Report suspected vulnerabilities privately using GitHub Private Vulnerability
Reporting / Security Advisories on this repository:

- `https://github.com/kcenon/dcmtk-docker/security/advisories/new`

Include steps to reproduce, affected configuration or overlay, and any relevant
logs. Verified reports receive a coordinated fix release and advisory once
resolved.

## Intended Scope and Security Boundaries

`dcmtk-docker` is a **test harness** built around DCMTK `dcmqrscp`, `storescp`,
and `wlmscpfs` — it is **not** intended for unisolated clinical or production
deployments without external network controls:

- **Default profile**: `config/dcmqrscp-*.cfg.template` uses `ANY` Peers
  (accepting any Calling AE Title) over cleartext DICOM, with published ports
  bound to loopback (`PACS_BIND_ADDR=127.0.0.1`).
- **All five containers hardened**: `pacs-server`, `pacs-server-2`,
  `storescp-receiver`, `mwl-server`, and `test-client` run non-root (`pacs`
  `10001:10001` for SCPs; `${HOST_UID:-10001}:${HOST_GID:-10001}` with
  supplementary group `10001` for `test-client`), drop all Linux capabilities
  (`cap_drop: [ALL]`), set `no-new-privileges:true`, and mount `read_only: true`
  root filesystems with `/tmp` `tmpfs`.
- **Restricted AE whitelist overlay (`docker-compose.restricted.yml`)**:
  enforces `HostTable` `all_peers` on `pacs-server` and `pacs-server-2`.
  `EXTRA_PEERS` registers outbound C-MOVE destinations only by default
  (`EXTRA_PEERS_ALLOW_INBOUND=false`) and validates inputs strictly inside
  containers (`EXTRA_PEERS_STRICT=true`). `storescp-receiver` and `mwl-server`
  remain unauthenticated to Calling AE Titles in every mode (DCMTK limitation).
- **Mutual TLS overlay (`docker-compose.tls.yml`)**: enforces X.509 v3 mTLS
  (`+tls` / `+cf` / `-rc`) on `pacs-server`, `pacs-server-2`, and
  `storescp-receiver`. `ca-key.pem` is generated ephemerally during signing and
  deleted immediately (never persisted to any runtime volume),
  `gen-certs.sh` installs all PEM and `.san.sig` files atomically via
  same-volume `mktemp` + `chmod` + `mv -f` staging under `flock`,
  `server-key.pem` (`0600`) stays isolated in `tls-certs`, and `test-client`
  mounts only `tls-client-certs` (`ca-cert.pem` and `0640` client keypair);
  SCPs share one test-harness PKI trust domain (`tls-certs` + `tls-client-certs`)
  so any SCP can initialize credentials and `healthcheck-pacs.sh` can self-probe
  with delimiter-anchored SAN matching (`-verify_return_error` plus
  `-verify_hostname` / `-verify_ip`), and `tests/test-tls.sh` verifies live
  `-verify_hostname` SAN matching against all three TLS SCPs.
  `docker-compose.restricted.yml` and `docker-compose.tls.yml` stack in either
  `-f` order via `healthcheck-pacs.sh` without downgrading mTLS healthchecks or
  losing `pacs-server`'s `180s` `start_period`. Outgoing C-MOVE
  sub-associations, `movescu`, and `wlmscpfs` remain cleartext in DCMTK 3.6.9.
- **Supply chain & vulnerability scanning**: base image pinned by SHA256 digest,
  GitHub Actions repository policy restricts external actions to an explicit
  allowlist (`allowed_actions: selected` — GitHub-owned, verified creators, and
  pinned allowlisted actions) with `sha_pinning_required: true`, `doc-audit.yml`
  Python dependencies are hash-pinned (`--require-hashes`), `static-analysis.yml`
  enforces `shellcheck` across both repo scripts and `.github/actions/*/action.yml`
  composite actions, `release-image.yml` gates `v*` pushes via `verify-tag`
  (`VERSION`/`CHANGELOG.md`/`origin/main` ancestry, paired with the immutable
  `Protect release tags` ruleset) and `security-scan.yml` (on `main` pushes and
  weekly schedule) verify container hygiene via
  `.github/actions/verify-image-hygiene`, capture `dpkg-manifest-<arch>.txt` for
  build auditability, scan native `amd64` + `arm64` images with Trivy, and upload
  `CRITICAL,HIGH`-filtered SARIF findings (`limit-severities-for-sarif: true`) to
  GitHub Code Scanning. `test-isolation.yml` verifies runtime execution and
  fixable `CRITICAL,HIGH` CVE gates on both `amd64` and `arm64`, and tagged
  releases publish signed build-provenance (verifiable on the multi-arch index)
  and per-arch SPDX SBOM attestations via `actions/attest` (verifiable via
  `gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker@<arch-digest> --owner kcenon --predicate-type https://spdx.dev/Document`).

## Upstream Unfixed CVE Triage

- **Fixable CVE gate**: Any fixable `CRITICAL` or `HIGH` CVE fails PR CI,
  release image pushes, and weekly scheduled Trivy scans
  (`ignore-unfixed: true`, `exit-code: 1`).
- **Unfixed upstream Debian `trixie` advisories**: Upstream advisories without a
  published Debian fix yet (for example in `libxml2` or `libdcmtk19` tracked by
  Debian Security Tracker) are still logged in full Trivy reports
  (`ignore-unfixed: false`), uploaded to GitHub Code Scanning via SARIF
  (`trivy-dcmtk-docker-amd64` / `trivy-dcmtk-docker-arm64`), and retained in
  release evidence artifacts.
- **Compensating controls**: Impact is bounded by the isolated test-harness
  deployment model (`PACS_BIND_ADDR=127.0.0.1`, non-root `10001:10001`,
  `cap_drop: [ALL]`, `read_only: true`, `noexec` `/tmp`, optional Calling-AE
  whitelist and mTLS overlays). Because `Dockerfile` runs `apt-get upgrade` and
  accepts `dcmtk=3.6.9-*` security revisions, rebuilding cleanly absorbs
  upstream fixes once Debian releases patched packages.

For production-adjacent hardening guidance, see
[docs/10_security.md](docs/10_security.md) and
[config/dcmqrscp-production.cfg.example](config/dcmqrscp-production.cfg.example).
