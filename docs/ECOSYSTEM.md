# Ecosystem Integration

## Position in kcenon Ecosystem

- **Tier:** Supporting Infrastructure (`Infra`)
- **Lifecycle Status:** `active`
- **Role:** Standalone Dockerized DCMTK PACS integration test environment providing query/retrieve PACS servers (`dcmqrscp`), a C-STORE receiver (`storescp`), a Modality Worklist server (`wlmscpfs`), and an SCU test client container.

## Dependencies

| System | Requirement | Purpose |
|--------|-------------|---------|
| *(none)* | — | Standalone Docker test peer with no kcenon C++ build dependencies |

## Used By

| System | Relationship | How It Uses `dcmtk-docker` |
|--------|--------------|----------------------------|
| [pacs_system](https://github.com/kcenon/pacs_system) | Integration test peer | DICOM C-ECHO, C-STORE, C-FIND, C-MOVE, MWL, and TLS interoperability testing |
| [pacs_bridge](https://github.com/kcenon/pacs_bridge) | Integration test peer | Modality Worklist (MWL) and DICOM gateway integration testing |
| [dicom_viewer](https://github.com/kcenon/dicom_viewer) | Integration test peer | PACS connectivity (C-ECHO, C-FIND, C-MOVE, C-STORE) integration testing |

## All Ecosystem Systems

| Tier | System | Status | Description | Repository |
|------|--------|--------|-------------|------------|
| 0 | common_system | `active` | Foundation interfaces, `Result<T>`, DI, resilience | [Repo](https://github.com/kcenon/common_system) |
| 1 | thread_system | `active` | Thread pools, DAG scheduling, lock-free queues | [Repo](https://github.com/kcenon/thread_system) |
| 1 | container_system | `active` | Type-safe containers and serialization | [Repo](https://github.com/kcenon/container_system) |
| 2 | logger_system | `active` | Async logging, pluggable writers, encryption | [Repo](https://github.com/kcenon/logger_system) |
| 3 | monitoring_system | `active` | Metrics, distributed tracing, health monitoring | [Repo](https://github.com/kcenon/monitoring_system) |
| 3 | database_system | `active` | Multi-backend DAL (PostgreSQL, MySQL, SQLite, MongoDB, Redis) | [Repo](https://github.com/kcenon/database_system) |
| 4 | network_system | `active` | Zero-Asio C++20 networking (TCP/TLS, UDP/DTLS, QUIC, HTTP/1-3, WebSocket, gRPC) | [Repo](https://github.com/kcenon/network_system) |
| 5 | messaging_system | `experimental` | Pub/sub, request/reply, event streaming, pipelines | [Repo](https://github.com/kcenon/messaging_system) |
| 5 | file_trans_system | `active` | Chunk-based streaming file transfer with LZ4 & AES-256-GCM | [Repo](https://github.com/kcenon/file_trans_system) |
| 5 | pacs_system | `active` | Native C++20 DICOM PACS (DIMSE, DICOMweb, codecs, IHE) | [Repo](https://github.com/kcenon/pacs_system) |
| 6 | pacs_bridge | `active` | HIS/RIS HL7 v2 / FHIR R4 gateway for PACS | [Repo](https://github.com/kcenon/pacs_bridge) |
| 6 | dicom_viewer | `active` | Headless DICOM server + web viewer (3D/MPR, PACS integration) | [Repo](https://github.com/kcenon/dicom_viewer) |
| Infra | vcpkg-registry | `active` | Public vcpkg custom registry for Core 8 packages | [Repo](https://github.com/kcenon/vcpkg-registry) |
| Infra | **dcmtk-docker** *(Current)* | `active` | Dockerized DCMTK PACS integration test environment | [Repo](https://github.com/kcenon/dcmtk-docker) |

## Ecosystem Overview

See [kcenon Ecosystem Overview](https://github.com/kcenon/common_system/blob/main/docs/ECOSYSTEM_OVERVIEW.md) for the complete 14-repository dependency graph, version compatibility matrix, and vcpkg baseline guide.
