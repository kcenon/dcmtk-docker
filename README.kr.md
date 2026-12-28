# DCMTK PACS 테스트 환경

**Status: active** | **최신 릴리스:** [v0.9.0](https://github.com/kcenon/dcmtk-docker/releases/tag/v0.9.0) ([변경 이력](CHANGELOG.md))

**언어:** [English](README.md) | **한국어**

[![Test Isolation](https://github.com/kcenon/dcmtk-docker/actions/workflows/test-isolation.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/test-isolation.yml)
[![Host tests](https://github.com/kcenon/dcmtk-docker/actions/workflows/host-tests.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/host-tests.yml)
[![Static Analysis](https://github.com/kcenon/dcmtk-docker/actions/workflows/static-analysis.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/static-analysis.yml)
[![Documentation Audit](https://github.com/kcenon/dcmtk-docker/actions/workflows/doc-audit.yml/badge.svg)](https://github.com/kcenon/dcmtk-docker/actions/workflows/doc-audit.yml)

## 개요

DCMTK 기반의 Docker PACS 통합 테스트 환경입니다.
`./pacs.sh up` 명령 하나로 두 개의 Query/Retrieve PACS 서버, C-STORE 수신기,
Modality Worklist 서버, DCMTK CLI 도구를 갖춘 클라이언트 컨테이너를 단일
Docker 네트워크에 기동합니다.

## 빠른 시작

서명된 멀티아키텍처(`linux/amd64`, `linux/arm64`) 이미지가 `ghcr.io/kcenon/dcmtk-docker`에 게시되어 있으며, 목적에 따라 세 가지 실행 방식 중 하나를 선택할 수 있습니다:

**1. 단일 컨테이너 PACS (`docker run`, 보안 강화):**
```bash
docker run -d --name dcmtk-pacs \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/db \
  -p 127.0.0.1:11112:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0
```

**2. 단일 Compose 파일 5개 서비스 기동 (저장소 복제 불필요):**
```bash
curl -fsSLO https://github.com/kcenon/dcmtk-docker/releases/download/v0.9.0/docker-compose.standalone.yml
docker compose -f docker-compose.standalone.yml up -d --wait
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-echo.sh
```

**3. 저장소 복제 실행 (사전 빌드 GHCR 이미지 또는 로컬 소스 빌드):**
```bash
# GHCR 이미지로 로컬 빌드 없이 기동 (소스에서 직접 빌드하려면 `./pacs.sh up`)
./pacs.sh up --ghcr

# 전체 테스트 스위트 실행
./pacs.sh test

# 서비스 상태 확인
./pacs.sh status
```

`./pacs.sh test`는 `tests/test-all.sh`를 통해 C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET,
Modality Worklist, 동적 피어, Transfer Syntax, 부하 스모크, 프로토콜 커버리지
스위트를 실행합니다. PixelData, 동적 C-MOVE 전달, TLS 스위트는 해당 설정이
활성화된 경우에만 실행됩니다.

> **참고:** `.env` 파일은 선택 사항입니다. `docker-compose.yml`은
> `${VAR:-default}` 보간을 사용하므로 `.env`가 없어도 기본값이 적용됩니다.
> `env.default`는 `./pacs.sh up`이 사용자 정의용으로 복사하는 템플릿이며
> Docker Compose가 직접 읽지 않습니다.

## 요구사항

- Docker Engine 20.10+ 및 Docker Compose V2
- 호스트 포트 11112–11115 사용 가능 (`.env`에서 변경 가능)

## 아키텍처

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/diagrams/docker-network-topology-dark.svg">
  <img src="docs/assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5개 서비스 Docker 네트워크 및 스토리지 토폴로지">
</picture>

멀티 역할 이미지 디스패치, DIMSE C-MOVE 시퀀스, 오버레이 구조는 [아키텍처 문서](docs/ARCHITECTURE.kr.md) ([English](docs/ARCHITECTURE.md))를 참조하세요.

## 서비스 구성

| 서비스 | AE Title | 호스트 포트 | 역할 | 프로세스 |
|--------|----------|-------------|------|----------|
| pacs-server | `DCMTK_PACS` | 11112 | 기본 PACS (C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET) | `dcmqrscp` |
| pacs-server-2 | `DCMTK_PAC2` | 11113 | 다중 PACS 테스트용 보조 PACS | `dcmqrscp` |
| storescp-receiver | `STORE_SCP` | 11114 | C-MOVE 목적지 / 독립 수신기 | `storescp` |
| mwl-server | `DCMTK_WLM` | 11115 | Modality Worklist SCP (`findscu -W`) | `wlmscpfs` |
| test-client | `TEST_SCU` | — | 대화형 SCU 도구 컨테이너 | `sleep infinity` |

5개 서비스는 모두 동일한 [`Dockerfile`](Dockerfile)(`debian:trixie-slim` + Debian DCMTK 3.6.9)로 빌드됩니다.
베이스 다이제스트는 고정되어 있으며 Debian 3.6.9 보안 개정이 적용됩니다
([빌드 정책](docs/09_configuration.md#image-and-package-version-policy) 참조).
PACS 실행 파일은 동시 C-STORE 파일명 충돌을 막는 [원자적 파일명 예약 패치](patches/atomic-store-filenames.patch)를
적용해 Debian 소스에서 다시 빌드하며, SCU 및 코덱 도구는 패키지 바이너리를 사용합니다.
실행할 서비스는 `ROLE` 환경 변수로 선택합니다.

## 지원 기능

DCMTK `dcmqrscp` 기반의 클래식 DIMSE 테스트 PACS이며, 기본적으로 비압축 전송 구문을
사용하고 선택적 무손실 압축 Transfer Syntax를 지원합니다.

| 기능 | 지원 | 비고 |
|------|:----:|------|
| C-ECHO (연결 검증) | ✅ | DICOM 기반 헬스체크로 사용 |
| C-STORE (영상 저장) | ✅ | 실제 조회 가능한 `index.dat` 아카이브에 색인 |
| C-FIND (조회) | ✅ | Patient Root / Study Root (`PATIENT`/`STUDY`/`SERIES`/`IMAGE`), 와일드카드(`*`, `?`), 날짜 범위 검증 |
| C-MOVE (전송 요청) | ✅ | 노드 간 전송 (`STUDY`/`SERIES`/`IMAGE`) 및 미등록 목적지 거부 검증 (HostTable 등록 필요) |
| C-GET (직접 수신) | ✅ | `getscu`로 CT/MR/CR 스터디 및 `SERIES`/`IMAGE`/빈 조회 수신 후 건수, UID, 메타데이터, PixelData 비교 |
| IOD 및 프로토콜 커버리지 | ✅ | RGB SC, Multi-frame US, Basic Text SR, Encapsulated PDF, `ISO_IR 192` UTF-8 질의·수신, 프라이빗 태그, 4096B PDU, List-of-UID·DA/TM 범위, C-FIND-CANCEL, TS/SOP/레벨 거부, 중복 덮어쓰기, Patient Root C-GET, 12연결 버스트, 스토리지 쿼터 경계 및 mTLS 실행 검증 |
| 비압축 Transfer Syntax | ✅ | Implicit VR LE, Explicit VR LE, Explicit VR BE |
| AE Title 접근 제어 | ✅ | 선택적 제한(화이트리스트) 프로필 제공 |
| 비루트 / 읽기 전용 컨테이너 | ✅ | 5개 서비스 모두 비루트 사용자, `cap_drop: [ALL]`, `read_only: true`(`/tmp` tmpfs)로 실행 (`test-client`는 `HOST_UID`/`HOST_GID`로 `./data` 호스트 UID/GID 사용) |
| 무손실 압축 Transfer Syntax | ✅ | `DICOM_TRANSFER_SYNTAX`로 JPEG Lossless, JPEG-LS Lossless, RLE, Deflated Explicit VR LE 지원 (JPEG 2000 코덱 없음) |
| DICOMweb (WADO-RS / QIDO-RS / STOW-RS) | ❌ | DCMTK 미지원 기능 |
| Modality Worklist (MWL) | ✅ | `wlmscpfs`(`mwl-server`)로 제공 (`findscu -W`로 조회) |
| MPPS / Storage Commitment | ❌ | DCMTK에 해당 SCP 없음 — Orthanc / dcm4chee 사용 |
| TLS 보안 전송 | ✅ | `pacs-server`, `pacs-server-2`, `storescp-receiver`에서 X.509 v3 SAN/EKU, 키 격리, `-rc` 상호 TLS 및 평문/미인증 CA 차단을 CI 검증 (송신 C-MOVE, `movescu`, `wlmscpfs`는 평문) |

DICOMweb, MPPS, Storage Commitment 워크플로는 [Orthanc](https://www.orthanc-server.com/) 또는
[dcm4chee-arc-light](https://github.com/dcm4che/dcm4chee-arc-light)를 사용하세요.

## CLI 래퍼 (`pacs.sh`)

통합 CLI 스크립트로 주요 작업을 실행합니다:

| 명령 | 동작 |
|------|------|
| `./pacs.sh up [--ghcr \| --pull \| --build]` | `.env` 자동 설정, 서비스 기동 (`--ghcr` GHCR 이미지, `--pull` 태그 갱신, 기본 로컬 빌드), 헬스 대기 |
| `./pacs.sh down` | 모든 서비스 중지 |
| `./pacs.sh status` | 서비스 상태, 포트, AE Title 출력 |
| `./pacs.sh test [suite]` | 테스트 실행 (`all`, `echo`, `store`, `find`, `move`, `get`, `pixeldata`, `transfer-syntax`, `load-smoke`, `concurrent-store`, `worklist`, `adhoc-peers`, `adhoc-cmove`, `protocol-coverage`, `tls`) |
| `./pacs.sh add-peer <name> <ae> <host> <port>` | 동적 C-MOVE 목적지 등록 및 PACS 재시작 |
| `./pacs.sh logs [service]` | 로그 실시간 조회 |
| `./pacs.sh shell` | `test-client` 컨테이너 bash 셸 실행 |
| `./pacs.sh reset` | 볼륨 초기화 후 새로 시작 |
| `./pacs.sh clean` | 모든 컨테이너, 이미지, 볼륨 제거 |
| `./pacs.sh clean-data [--dry-run]` | 호스트 생성 DICOM 데이터 삭제 (`data/dicom-templates` 보존) |
| `./pacs.sh echo [host] [port] [called-ae] [calling-ae]` | 빠른 C-ECHO 연결 확인 |
| `./pacs.sh version` | `dcmtk-docker` 버전 출력 |
| `./pacs.sh help` | 사용법 및 예제 출력 |

> `restricted-mode` 스위트는 `pacs.sh test`가 아니라 Compose 오버레이로 실행합니다.
> [제한 AE 화이트리스트 프로필](docs/10_security.md#restricted-ae-whitelist-profile-opt-in)을 참조하세요.

## 설정

`env.default`를 `.env`로 복사해 호스트 포트, AE Title, 자원 제한, 동적 C-MOVE 피어를 변경할 수 있습니다.
모든 환경 변수 기본값과 `dcmqrscp` 템플릿 설명은 [docs/09_configuration.md](docs/09_configuration.md)에 있습니다.

## 보안

기본 구성은 격리된 테스트 네트워크 전용이며 **운영 환경에 적합하지 않습니다**:

- 양쪽 PACS 서버는 모든 Calling AE Title(`ANY` Peers) 연결을 허용합니다.
- 게시 포트는 기본적으로 루프백(`127.0.0.1`, `PACS_BIND_ADDR`)에만 바인딩됩니다.
  `PACS_BIND_ADDR=0.0.0.0`을 설정하면 모든 인터페이스에 노출되며 `ufw` 같은 호스트 방화벽을 우회합니다.
- 제한 프로필(`docker-compose.restricted.yml`)은 두 PACS 서버에만 AE 화이트리스트를 적용하며,
  `storescp-receiver`와 `mwl-server`는 모든 모드에서 호출자를 제한하지 않습니다.

자세한 내용은 [docs/10_security.md](docs/10_security.md)를 참조하세요.

## 문서

| 문서 | 내용 |
|------|------|
| [문서 등록부](docs/README.md) | 모든 활성 문서 SSOT 색인 (`DCM-*`) |
| [아키텍처](docs/ARCHITECTURE.kr.md) | 멀티 역할 이미지, 5-서비스 토폴로지, DIMSE 흐름, 오버레이 ([English](docs/ARCHITECTURE.md)) |
| [사용 설명서](docs/05_usage_guide.kr.md) | 설치, CLI 레퍼런스, DICOM 작업·오버레이 예제, 문제 해결 ([English](docs/05_usage_guide.md)) |
| [PACS 연동 테스트 가이드](docs/13_pacs_integration_testing.kr.md) | 외부 시스템 연동 토폴로지, C-MOVE 콜백, mTLS·제한 모드 클라이언트 설정 및 CI 패턴 ([English](docs/13_pacs_integration_testing.md)) |
| [DICOM 작업](docs/07_dicom_operations.md) | 시작/중지, C-ECHO/STORE/FIND/MOVE 예제, 외부 앱 연동 |
| [테스트 스위트](docs/08_test_suite.md) | 테스트 스위트, Transfer Syntax, 부하 스모크, 픽스처, PixelData |
| [설정 레퍼런스](docs/09_configuration.md) | 환경 변수 기본값 및 `dcmqrscp` 템플릿 |
| [보안 가이드](docs/10_security.md) | `ANY` 피어, 화이트리스트, 컨테이너 강화, 바인드 주소, 제한 프로필 |
| [문제 해결](docs/11_troubleshooting.md) | 연결 거부, C-MOVE 목적지, Transfer Syntax, 데이터 누락 |
| [개발 및 구조](docs/12_development.md) | 저장소 구조, 재빌드, `custom` 역할, DICOM 파일 검사 |
| [dcmqridx 동작](docs/06_dcmqridx_behavior.md) | 테스트 데이터 색인 시점 및 `.indexed` 마커 |
| [README 정책](docs/contributing/README_POLICY.md) | `scripts/readme_lint.py` 검사 규칙 |
| [에코시스템 통합](docs/ECOSYSTEM.md) | 14개 저장소 kcenon 에코시스템 내 역할 및 연동 시스템 |

초기 `0.1.0` 설계 문서 아카이브: [DCMTK 및 DICOM 조사](docs/archive/01_research_dcmtk_dicom.md),
[Docker 접근 방식](docs/archive/02_research_docker_approaches.md),
[초기 아키텍처 설계](docs/archive/03_architecture_design.md),
[초기 작업 계획](docs/archive/04_work_plan.md).

## 에코시스템 통합

`dcmtk-docker`는 kcenon 에코시스템에서 [pacs_system](https://github.com/kcenon/pacs_system), [pacs_bridge](https://github.com/kcenon/pacs_bridge), [dicom_viewer](https://github.com/kcenon/dicom_viewer)의 독립 DICOM PACS 통합 테스트 피어 역할을 합니다.
자세한 내용은 [docs/ECOSYSTEM.md](docs/ECOSYSTEM.md)와 [kcenon Ecosystem Overview](https://github.com/kcenon/common_system/blob/main/docs/ECOSYSTEM_OVERVIEW.md)를 참조하세요.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/diagrams/ecosystem-self-dark.svg">
  <img src="docs/assets/diagrams/ecosystem-self.svg" alt="kcenon 14개 저장소 에코시스템 토폴로지 내 dcmtk-docker 위치">
</picture>

## 라이선스

MIT 라이선스에 따라 배포됩니다. 전문은 [LICENSE](LICENSE) 파일을 참조하세요.
