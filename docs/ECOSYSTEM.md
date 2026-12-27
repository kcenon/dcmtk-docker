---
doc_id: "DCM-INTR-001"
doc_title: "Ecosystem Integration - dcmtk-docker"
doc_version: "1.0.0"
doc_date: "2026-12-28"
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

For step-by-step external SUT integration topologies, C-MOVE callbacks, mTLS/restricted client recipes, and CI templates, see [PACS Integration Testing Guide](13_pacs_integration_testing.md) ([한국어](13_pacs_integration_testing.kr.md)).

## All Ecosystem Systems

| Tier | System | Status | Description | Repository |
|------|--------|--------|-------------|------------|
| 0 | common_system | `active` | C++20: Result<T>, IExecutor, ILogger, IMonitor, DI, EventBus | [Repo](https://github.com/kcenon/common_system) |
| 1 | thread_system | `active` | C++20: Thread pools, DAG scheduler, MPMC lock-free queues | [Repo](https://github.com/kcenon/thread_system) |
| 1 | container_system | `active` | C++20: Value containers, Binary/JSON/XML/MsgPack codecs | [Repo](https://github.com/kcenon/container_system) |
| 2 | logger_system | `active` | C++20: Async logging, encrypted rotating sinks, OTLP | [Repo](https://github.com/kcenon/logger_system) |
| 3 | monitoring_system | `active` | C++20: metric_factory, TLS buffers, tracing, health alerts | [Repo](https://github.com/kcenon/monitoring_system) |
| 3 | database_system | `active` | C++20: Unified DAL (PostgreSQL/SQLite/Mongo/Redis), pool | [Repo](https://github.com/kcenon/database_system) |
| 4 | network_system | `active` | C++20: Zero-Asio I/O, OpenSSL 3.5+ TLS, HTTP1-3/QUIC/gRPC | [Repo](https://github.com/kcenon/network_system) |
| 5 | messaging_system | `experimental` | C++20: Pub/sub, task queues, topic routing (ILogger DI) | [Repo](https://github.com/kcenon/messaging_system) |
| 5 | file_trans_system | `active` | C++20: Chunked transfer, LZ4, AES-256-GCM, sliding window | [Repo](https://github.com/kcenon/file_trans_system) |
| 5 | pacs_system | `active` | C++20: DICOM DIMSE, DICOMweb, codecs, WAL storage, XDS | [Repo](https://github.com/kcenon/pacs_system) |
| 6 | pacs_bridge | `active` | C++23: HL7 v2 MLLP / FHIR R4 (Subscription) to MWL/MPPS | [Repo](https://github.com/kcenon/pacs_bridge) |
| 6 | dicom_viewer | `active` | C++23: Crow REST/WS + React 18 viewer, RenderSessionManager | [Repo](https://github.com/kcenon/dicom_viewer) |
| Infra | vcpkg-registry | `active` | C++20: Public custom registry for Core 8 kcenon ports | [Repo](https://github.com/kcenon/vcpkg-registry) |
| Infra | **dcmtk-docker** *(Current)* | `active` | C++17: Debian trixie + DCMTK 3.6.9 5-service PACS peer | [Repo](https://github.com/kcenon/dcmtk-docker) |

## Ecosystem Overview

See [kcenon Ecosystem Overview](https://github.com/kcenon/common_system/blob/main/docs/ECOSYSTEM_OVERVIEW.md) for the complete 14-repository dependency graph, version compatibility matrix, and vcpkg baseline guide.
