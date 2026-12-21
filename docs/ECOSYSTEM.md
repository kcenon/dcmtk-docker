---
doc_id: "DCM-INTR-001"
doc_title: "Ecosystem Integration - dcmtk-docker"
doc_version: "1.0.0"
doc_date: "2026-12-21"
doc_status: "Released"
project: "dcmtk-docker"
category: "INTR"
---

# Ecosystem Integration

## Position in kcenon Ecosystem

- **Tier:** Supporting Infrastructure (`Infra`)
- **Lifecycle Status:** `active`
- **Role:** Standalone Dockerized DCMTK `3.6.9` (`debian:trixie-slim`) PACS integration test environment providing two query/retrieve PACS servers (`dcmqrscp` with atomic store filename patch), a C-STORE receiver (`storescp`), a Modality Worklist server (`wlmscpfs`), and an SCU test client container.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/ecosystem-self-dark.svg">
  <img src="assets/diagrams/ecosystem-self.svg" alt="kcenon 14-repository ecosystem topology highlighting dcmtk-docker">
</picture>

## Dependencies

| System | Requirement | Purpose |
|--------|-------------|---------|
| *(none)* | -- | Standalone Docker test peer with no kcenon C++ build dependencies |

## Used By

| System | Relationship | How It Uses `dcmtk-docker` |
|--------|--------------|----------------------------|
| [pacs_system](https://github.com/kcenon/pacs_system) | Integration test peer | DICOM C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET, MWL, and TLS interoperability testing |
| [pacs_bridge](https://github.com/kcenon/pacs_bridge) | Integration test peer | Modality Worklist (MWL) and DICOM gateway integration testing |
| [dicom_viewer](https://github.com/kcenon/dicom_viewer) | Integration test peer | PACS connectivity (C-ECHO, C-FIND, C-MOVE, C-STORE) integration testing |

## All Ecosystem Systems

| Tier | System | Status | Description | Repository |
|------|--------|--------|-------------|------------|
| 0 | common_system | `active` | Foundation interfaces, `Result<T>`, DI, resilience | [Repo](https://github.com/kcenon/common_system) |
| 1 | thread_system | `active` | Thread pools, DAG scheduling, lock-free queues | [Repo](https://github.com/kcenon/thread_system) |
| 1 | container_system | `active` | Type-safe containers and serialization | [Repo](https://github.com/kcenon/container_system) |
| 2 | logger_system | `active` | Async logging, rotating/encrypted writers, OTLP | [Repo](https://github.com/kcenon/logger_system) |
| 3 | monitoring_system | `active` | Metrics (`metric_factory`), tracing, health monitoring | [Repo](https://github.com/kcenon/monitoring_system) |
| 3 | database_system | `active` | Multi-backend DAL (PostgreSQL, SQLite, MongoDB, Redis), pool | [Repo](https://github.com/kcenon/database_system) |
| 4 | network_system | `active` | Zero-Asio C++20 networking (TCP/TLS, UDP/DTLS, QUIC, HTTP/1-3, WebSocket, gRPC) | [Repo](https://github.com/kcenon/network_system) |
| 5 | messaging_system | `experimental` | Pub/sub, task queues, topic routing (`ILogger` DI) | [Repo](https://github.com/kcenon/messaging_system) |
| 5 | file_trans_system | `active` | Chunk-based streaming file transfer with LZ4 & AES-256-GCM | [Repo](https://github.com/kcenon/file_trans_system) |
| 5 | pacs_system | `active` | Native C++20 DICOM PACS (DIMSE, DICOMweb, codecs, WAL storage, IHE XDS) | [Repo](https://github.com/kcenon/pacs_system) |
| 6 | pacs_bridge | `active` | C++23 HIS/RIS HL7 v2 / FHIR R4 gateway for PACS | [Repo](https://github.com/kcenon/pacs_bridge) |
| 6 | dicom_viewer | `active` | C++23 headless Crow server + React 18 DICOM/3D web viewer | [Repo](https://github.com/kcenon/dicom_viewer) |
| Infra | vcpkg-registry | `active` | Public vcpkg custom registry for Core 8 packages | [Repo](https://github.com/kcenon/vcpkg-registry) |
| Infra | **dcmtk-docker** *(Current)* | `active` | Dockerized DCMTK 3.6.9 PACS integration test environment (`v0.3.0`) | [Repo](https://github.com/kcenon/dcmtk-docker) |

## Ecosystem Overview

See [kcenon Ecosystem Overview](https://github.com/kcenon/common_system/blob/main/docs/ECOSYSTEM_OVERVIEW.md) for the complete 14-repository dependency graph, version compatibility matrix, and vcpkg baseline guide.
