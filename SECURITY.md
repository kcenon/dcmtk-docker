# Security Policy

## Supported Versions

Security fixes and container image updates are applied to the active release
line on `main` and integrated through `develop`:

| Version | Supported | Notes |
|---------|-----------|-------|
| `0.5.x` (latest on `main`) | Yes | Digest-pinned `debian:trixie-slim` with `dcmtk=3.6.9-*` security updates |
| `< 0.5.0` | No | Upgrade to the latest tagged release |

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
  `server-key.pem` (`0600`) stays isolated in `tls-certs`, and `test-client`
  mounts only `tls-client-certs` (`ca-cert.pem` and `0640` client keypair).
  `docker-compose.restricted.yml` and `docker-compose.tls.yml` can be stacked
  cleanly to enforce both Calling AE whitelisting and mTLS. Outgoing C-MOVE
  sub-associations, `movescu`, and `wlmscpfs` remain cleartext in DCMTK 3.6.9.
- **Supply chain & vulnerability scanning**: base image pinned by SHA256 digest,
  all GitHub Actions pinned by 40-character commit SHA, `release-image.yml` and
  weekly `security-scan.yml` scan with Trivy, and tagged releases publish
  signed build-provenance and SPDX SBOM attestations.

For production-adjacent hardening guidance, see
[docs/10_security.md](docs/10_security.md) and
[config/dcmqrscp-production.cfg.example](config/dcmqrscp-production.cfg.example).
