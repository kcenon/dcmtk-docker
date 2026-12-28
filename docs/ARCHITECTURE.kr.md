---
doc_id: "DCM-ARCH-002"
doc_title: "아키텍처 문서 - dcmtk-docker"
doc_version: "0.9.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "ARCH"
---

# 아키텍처 문서 - dcmtk-docker

> **SSOT**: 이 문서는 **dcmtk-docker 아키텍처** (`v0.9.0`)의 단일 진실 공급원(SSOT)입니다.

> **버전:** 0.9.0
> **최종 수정일:** 2026-12-28
> **언어:** [English](ARCHITECTURE.md) | **한국어**

---

## 목차

- [개요](#개요)
- [단일 이미지 멀티 역할 패턴](#단일-이미지-멀티-역할-패턴)
- [5-서비스 네트워크 및 스토리지 토폴로지](#5-서비스-네트워크-및-스토리지-토폴로지)
- [DIMSE C-MOVE 및 프로토콜 데이터 흐름](#dimse-c-move-및-프로토콜-데이터-흐름)
- [보안 및 Compose 오버레이](#보안-및-compose-오버레이)
- [테스트 데이터 및 CI 검증](#테스트-데이터-및-ci-검증)
- [에코시스템 위치](#에코시스템-위치)
- [초기 설계 아카이브](#초기-설계-아카이브)

---

## 개요

`dcmtk-docker`는 `debian:trixie-slim`과 DCMTK `3.6.9-*` 기반의 컨테이너화된 결정론적 DICOM 네트워크 통합 테스트 환경입니다. 단일 브리지 네트워크(`dicom-net`)에 5개 Docker Compose 서비스를 배치하여 DIMSE 검증(C-ECHO), 저장(C-STORE), 조회/전송(C-FIND, C-MOVE, C-GET), Modality Worklist(MWL), 무손실 압축 Transfer Syntax, 선택적 TLS 및 AE 화이트리스트 보안 프로필 테스트를 제공합니다.

| 구성 요소 | 기준 사양 (`v0.9.0`) | 기준 파일 |
|-----------|----------------------|-----------|
| 베이스 이미지 | `debian:trixie-slim` (다이제스트 고정) | [`Dockerfile`](../Dockerfile) |
| DICOM 툴킷 | DCMTK `3.6.9-*` (`apt`, 보안 개정 허용) | [`Dockerfile`](../Dockerfile), [`09_configuration.md`](09_configuration.md) |
| PACS 패치 | `dcmqrscp` 대상 C++17 `atomic-store-filenames.patch` | [`patches/build-pacs.sh`](../patches/build-pacs.sh) |
| 런타임 사용자 | 4개 SCP 비루트 `pacs:pacs` (`10001:10001`), `test-client` `${HOST_UID:-10001}` (`10001` 그룹, 독립 Compose는 `10001:10001`) | [`Dockerfile`](../Dockerfile), [`docker-compose.yml`](../docker-compose.yml), [`docker-compose.standalone.yml`](../docker-compose.standalone.yml) |
| 서비스 구성 | 5개 서비스 (`pacs-server`, `pacs-server-2`, `storescp-receiver`, `mwl-server`, `test-client`) | [`docker-compose.yml`](../docker-compose.yml) |
| 네트워크 / 볼륨 | 브리지 1개 (`dicom-net`), 네임드 볼륨 4개 (`pacs-data`, `pacs2-data`, `received-data`, `worklist-data`, 독립 Compose는 `testdata` 포함) | [`docker-compose.yml`](../docker-compose.yml), [`docker-compose.standalone.yml`](../docker-compose.standalone.yml) |
| 오버레이 | `docker-compose.ghcr.yml`, `docker-compose.tls.yml`, `docker-compose.restricted.yml` | [`05_usage_guide.kr.md`](05_usage_guide.kr.md), [`10_security.md`](10_security.md) |
| 라이선스 | MIT | [`LICENSE`](../LICENSE) |

---

## 단일 이미지 멀티 역할 패턴

5개 Compose 서비스는 모두 단일 멀티 스테이지 [`Dockerfile`](../Dockerfile)에서 빌드되며, 컨테이너 시작 시 [`scripts/entrypoint.sh`](../scripts/entrypoint.sh)가 `ROLE` 환경 변수에 따라 역할을 분기합니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/multi-role-image-pattern-dark.svg">
  <img src="assets/diagrams/multi-role-image-pattern.svg" alt="단일 보안 강화 Docker 이미지 빌드 스테이지 및 ROLE 기반 컨테이너 디스패치">
</picture>

### 멀티 스테이지 빌드 파이프라인

1. **`base` 스테이지**: 다이제스트가 고정된 `debian:trixie-slim` 이미지에서 `dcmtk=${DCMTK_PACKAGE_VERSION}`(기본 `3.6.9-*`), `gettext-base`(`envsubst`), `netcat-openbsd`(`nc`), `openssl`을 설치하고 설치된 개정 버전을 `/usr/share/doc/dcmtk/package-version.txt`에 기록합니다. SCU 및 코덱 바이너리(`echoscu`, `storescu`, `findscu`, `movescu`, `getscu`, `storescp`, `wlmscpfs`, `dcmcjpeg`, `dcmcjpls`, `dcmcrle`, `dcmdjpeg`, `dcmdjpls`, `dcmdrle`, `dcmconv`, `dcmdump`, `dump2dcm`, `dcmqridx`)는 Debian 배포판 바이너리를 그대로 사용합니다.
2. **`pacs-source` 및 `pacs-build` 스테이지**: `deb-src`를 활성화하여 동일한 버전의 Debian `dcmtk` 소스와 `libdcmtk-dev`를 내려받은 뒤 [`patches/build-pacs.sh`](../patches/build-pacs.sh)를 실행합니다. 이 스크립트는 먼저 무패치 배포판 라이브러리에서 [`patches/test-filename-reservation.cc`](../patches/test-filename-reservation.cc)를 실행하여 동시성 파일명 충돌(`allocations=128 reserved=0`)을 재현한 후, [`patches/atomic-store-filenames.patch`](../patches/atomic-store-filenames.patch)(`--fuzz=0`, `fork()` 이후 PID별 재시딩, `EINTR`/`EEXIST` 재시도, `dcmqrdb/libsrc/dcmqrdbi.cc`의 `open(..., O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0640)`)를 적용해 OpenSSL과 내장 사전을 포함한 정적 C++17 `dcmqrscp`를 빌드하고 `filename-reservation-test`(`first_unique=16 mode_ok=128 reserved=128`)를 통과시킵니다.
3. **최종 런타임 이미지**: 패치된 `/usr/local/bin/dcmqrscp`, 소스 저작권 파일, 패치 파일, 프로젝트 `VERSION`(`/usr/share/doc/dcmtk/dcmtk-docker-version.txt`)을 복사하고 `/usr/bin/dcmqrscp`를 `/usr/local/bin/dcmqrscp`로 심볼릭 링크합니다. 비루트 `pacs:pacs`(uid/gid `10001`) 계정을 생성하고 `/etc/dcmtk`와 내장 `/tests` 스위트는 읽기 전용 `root:root`로 유지한 채 역할 인식 `scripts/healthcheck-container.sh`(`HEALTHCHECK`)를 포함하고 `/dicom` 소유권만 `pacs:pacs`에 부여하며 `USER 10001:10001`로 전환합니다.

### 엔트리포인트 디스패치 (`scripts/entrypoint.sh`)

| `ROLE` | Compose 서비스 | 실행 바이너리 | 초기화 동작 |
|--------|----------------|---------------|-------------|
| `pacs-server` | `pacs-server`, `pacs-server-2` | `/usr/local/bin/dcmqrscp` | [`scripts/pacs-storage-recovery.sh`](../scripts/pacs-storage-recovery.sh) 호출(순수 `perl-base` 재귀 Part 10 스윕, 충돌 안전 `.corrupt/*.corrupt` 격리, `PACS_SEED_DAMAGED` 기반 `seed/` 자가 복구 및 `seed/` 우선 `dcmqridx` 색인, 양쪽 PACS 노드 기동 시 `dcmqridx -p` `index.dat` 정합성 검증 및 자동 재구축), Transfer Syntax 프리셋(`+xs`/`+xt`/`+xr`/`+xd`, `-xs`/`-xt`/`-xr`/`-xd`) 파싱, 허용 목록 `envsubst`(`0600`)로 `CONFIG_TEMPLATE` 렌더링, `EXTRA_PEERS` 주입, `pacs-data` 내 `${STORAGE_DIR}/${AE_TITLE}/seed` 시드 생성 및 원자적 `.indexed` 서명(`sig=<sha256>`)·0바이트 초기화 마커 처리, `TLS_ENABLED=true` 시 `--enable-tls` 확인 후 `dcmqrscp` 실행 |
| `storescp` | `storescp-receiver` | `storescp` | 수신 Transfer Syntax 플래그를 설정하고 `storescp --output-directory /dicom/received --sort-on-study-uid prefix --filename-extension .dcm` 실행 |
| `worklist` | `mwl-server` | `wlmscpfs` | `scripts/generate-worklist.sh`로 `/dicom/worklist/${WLM_AE_TITLE}/` 아래 `.wl` 항목 및 필수 `lockfile`을 생성한 뒤 `wlmscpfs -dfp /dicom/worklist --disable-file-reject` 실행 |
| `test-client` | `test-client` | `sleep infinity` | 이전 준비 플래그 제거 후 호스트 바인드 `./data`에 합성 테스트 데이터를 생성하고 `/tmp/dcmtk-test-client.ready`를 만든 뒤 `docker compose exec` 대기 |
| `custom` | *(일회성 `run`)* | `exec "$@"` | 장기 실행 데몬 없이 임의 명령 실행(`tests/test-tls-runtime.sh`, 일회성 `dcmdump` 등에 사용) |

---

## 5-서비스 네트워크 및 스토리지 토폴로지

모든 서비스는 단일 Docker 브리지 네트워크(`dicom-net`)에 연결되며, 4개 SCP 서비스는 내부적으로 `DICOM_PORT`(기본 `11112`)에서 수신 대기합니다. 호스트 포트는 서비스별로 `11112`–`11115`에 매핑되며 `PACS_BIND_ADDR`(기본 `127.0.0.1`)에 바인딩됩니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5개 서비스 네트워크, 호스트 포트, 네임드 볼륨 및 오버레이 구조도">
</picture>

### 서비스 매트릭스

| 서비스 | AE Title | 호스트 포트 | 내부 포트 | 사용자 | 네임드 볼륨 | 헬스체크 |
|--------|----------|-------------|-----------|--------|-------------|----------|
| `pacs-server` | `DCMTK_PACS` | `11112` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `pacs-data:/dicom/db` | `/usr/local/bin/healthcheck-pacs.sh` (`echoscu` 허용 모드 / `nc -z` 제한 평문 / `openssl s_client` mTLS `-verify_return_error` 및 SAN 검증; 오버레이 순서 무관) |
| `pacs-server-2` | `DCMTK_PAC2` | `11113` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `pacs2-data:/dicom/db` | `/usr/local/bin/healthcheck-pacs.sh` (`echoscu` 허용 모드 / `nc -z` 제한 평문 / `openssl s_client` mTLS `-verify_return_error` 및 SAN 검증; 오버레이 순서 무관) |
| `storescp-receiver` | `STORE_SCP` | `11114` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `received-data:/dicom/received` | `echoscu -aet HEALTHCHECK` (TLS 시 `+tls -rc`) |
| `mwl-server` | `DCMTK_WLM` | `11115` | `DICOM_PORT` (`11112`) | `pacs` (`10001`) | `worklist-data:/dicom/worklist` | `echoscu -aet HEALTHCHECK` |
| `test-client` | `TEST_SCU` | *(없음)* | *(없음)* | `${HOST_UID:-10001}` (`10001` 그룹) | `received-data`, `pacs-data:ro`, `pacs2-data:ro` | `test -f /tmp/dcmtk-test-client.ready` |

### 스토리지 및 바인드 마운트

- **4개 네임드 볼륨**: `pacs-data`와 `pacs2-data`는 각 PACS 데이터베이스(`index.dat` 및 `.dcm` 파일)를 격리하며, `received-data`는 C-MOVE로 전달된 파일을 저장하고 `test-client`에도 마운트되어 테스트 스크립트가 SOP Instance UID, 메타데이터, PixelData를 직접 검증할 수 있습니다. `worklist-data`는 MWL `.wl` 파일과 `lockfile`을 보관합니다.
- **호스트 바인드 마운트**: `./config:/etc/dcmtk:ro`는 양쪽 PACS에 설정 템플릿을 제공하고, `./data:/dicom/testdata`는 템플릿 덤프와 생성된 합성 데이터(`ct/`, `mr/`, `cr/`)를 공유하며, `./tests:/tests:ro`는 테스트 스크립트를 제공합니다.
- **`test-client` 준비 순서**: `depends_on`은 4개 SCP가 모두 `service_healthy`가 된 후 `test-client`를 시작합니다. `pacs-server`는 `realistic` PixelData 프로파일이 1 CPU 환경에서 초기 생성을 마칠 수 있도록 `start_period: 180s`를 갖습니다.

---

## DIMSE C-MOVE 및 프로토콜 데이터 흐름

요청 연결 자체로 객체를 반환하는 C-GET과 달리, DICOM C-MOVE는 두 개의 어소시에이션을 사용합니다. SCP는 정적 `HostTable`(및 런타임 `EXTRA_PEERS`)에서 Move Destination AE를 조회한 뒤 대상 AE로 별도의 C-STORE 어소시에이션을 열어 영상을 전송합니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE 2-어소시에이션 요청 및 C-STORE 서브오퍼레이션 시퀀스">
</picture>

### 프로토콜 기능 및 제약사항

- **C-ECHO / C-STORE / C-FIND / C-MOVE / C-GET**: `dcmqrscp`에서 제공하며 `tests/test-{echo,store,find,move,get}.sh`가 검증합니다. `dcmqrscp`는 `STUDY` 레벨 C-FIND의 `ModalitiesInStudy` 필터를 무시하므로 모달리티 필터링에는 `SERIES` 레벨의 `Modality` 키를 사용해야 합니다.
- **Modality Worklist (`wlmscpfs`)**: `scripts/fixture-manifest.sh`와 동일한 환자 식별자를 공유하는 `.wl` 항목을 `WLM_AE_TITLE`(`DCMTK_WLM`) 경로에서 제공하며 `findscu -W`로 조회합니다.
- **무손실 압축 Transfer Syntax**: `DICOM_TRANSFER_SYNTAX`(`uncompressed` 기본값, `jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, `deflated`)로 수신 허용 구문을 설정하고, `DICOM_MOVE_TRANSFER_SYNTAX`로 송신 C-MOVE 제안을 제어합니다. DCMTK 3.6.9의 `dcmqrscp`는 PixelData 트랜스코딩을 지원하지 않으므로 압축 C-MOVE 시에는 저장 인코딩과 송신 설정을 일치시켜야 합니다. JPEG 2000 코덱은 포함되지 않습니다.
- **동적 C-MOVE 피어 등록**: `EXTRA_PEERS="name=AE:host:port ..."` 또는 `./pacs.sh add-peer`를 사용하면 [`scripts/inject-extra-peers.sh`](../scripts/inject-extra-peers.sh)가 `/tmp/dcmqrscp.cfg`의 `all_peers` 앞에 항목을 삽입하며 기본값(`EXTRA_PEERS_ALLOW_INBOUND=false`, 컨테이너 내 `EXTRA_PEERS_STRICT=true`)에서는 송신 C-MOVE 목적지로만 동작합니다.

---

## 보안 및 Compose 오버레이

### 컨테이너 보안 강화

5개 서비스 모두 Linux capability를 전부 제거(`cap_drop: [ALL]`)하고 권한 상승을 차단(`no-new-privileges:true`)하며 `/tmp` `tmpfs`와 함께 `read_only: true` 루트 파일시스템으로 실행되고 `DICOM_MEM_LIMIT`(`512m`)·`DICOM_CPUS`(`1.0`) 자원 제한을 적용합니다. 4개 SCP는 비루트 `10001:10001`(`pacs`)로 비특권 포트(`11112 > 1024`)를 수신하며, `test-client`도 `${HOST_UID:-10001}:${HOST_GID:-10001}` + 보조 그룹 `10001`로 비루트 실행되어 루트 권한이나 capability 없이 `./data` 및 그룹 쓰기 가능한 `/dicom/received`를 다룹니다.

### 선택적 Compose 오버레이

| 오버레이 | 목적 | 동작 및 제약 |
|----------|------|--------------|
| [`docker-compose.tls.yml`](../docker-compose.tls.yml) | 수신 DICOM mTLS 인증 | `scripts/gen-certs.sh`로 `flock` 보호 하에 X.509 v3 테스트 인증서(SAN/KU/EKU)를 생성하며, 임시 CA 개인키는 서명 직후 즉시 삭제되어 `tls-certs`나 `tls-client-certs`에 영구 저장되지 않습니다. `0600` `server-key.pem`은 `tls-certs`에 격리하고 `test-client`에는 `tls-client-certs`(`ca-cert.pem` 및 `0640` 클라이언트 키쌍)만 마운트하며, 만료 임박·기존 `ca-key.pem` 잔존·`TLS_SERVER_SAN` 변경 시 자동 재생성됩니다. 두 오버레이 모두 `healthcheck:`를 재정의하지 않고 [`scripts/healthcheck-pacs.sh`](../scripts/healthcheck-pacs.sh)가 `-verify_return_error` + SAN `-verify_hostname`/`-verify_ip`로 mTLS를 검증하므로, `docker-compose.restricted.yml`과 `docker-compose.tls.yml`을 어떤 `-f` 순서로 결합해도 `pacs-server`의 `180s` `start_period`를 유지한 채 안전하게 기동합니다. `pacs-server`, `pacs-server-2`, `storescp-receiver`가 `+tls` / `+cf` / `-rc`로 기동하며(`--enable-tls` 또는 `--require-peer-cert` 미지원 시 즉시 실패), 송신 C-MOVE 서브오퍼레이션·`movescu`·`wlmscpfs`는 DCMTK 3.6.9에서 평문으로 유지됩니다. |
| [`docker-compose.restricted.yml`](../docker-compose.restricted.yml) | Calling AE 화이트리스트 적용 | 양쪽 PACS를 `*-restricted.cfg.template`(`Peers = all_peers`)로 전환하고 Docker DNS 역조회(PTR) 일치를 위해 `container_name`을 고정하며 `healthcheck:`는 재정의하지 않습니다(`docker-compose.yml`의 `scripts/healthcheck-pacs.sh`를 유지하여 결합 오버레이에서도 mTLS 검증과 `180s` `start_period`를 보존). `storescp-receiver`와 `mwl-server`는 모든 모드에서 열려 있습니다. |

기존 컨테이너가 실행 중일 때 [`pacs.sh`](../pacs.sh)는 `com.docker.compose.project.config_files` 레이블(`resolve_stack_compose_files`)을 읽어 `up`, `reset`, `add-peer`는 `strict` 모드로, `down`과 `clean`은 `soft` 모드로 활성화된 오버레이를 유지해 종료 시 교착 상태 없이 동작합니다.

---

## 테스트 데이터 및 CI 검증

- **단일 진실 공급원**: [`scripts/fixture-manifest.sh`](../scripts/fixture-manifest.sh)가 `OID_ROOT`, 환자 정보, Study/Series UID 및 건수(CT 5, MR 6, CR 2 = 총 13개 인스턴스)를 정의하며, `scripts/generate-test-data.sh`(`perl` `pack()` 버퍼 생성)와 `scripts/generate-worklist.sh`가 이를 참조합니다.
- **합성 PixelData**: [`scripts/pixel-data-profile.sh`](../scripts/pixel-data-profile.sh)는 `conservative`(CT 128x128, MR 128x128, CR 224x224) 및 `realistic`(CT 512x512, MR 256x256, CR 1024x1024) 프로파일을 제공합니다. 생성기는 `ct/`, `mr/`, `cr/` 폴더만 검사해 설정이 같으면 재사용하고 달라지면 자동 재생성합니다.
- **CI 검증 구조**:
  - [`host-tests.yml`](../.github/workflows/host-tests.yml): `scripts/tests/`의 호스트 Python 단위 테스트 실행(`test_ci_runtime_changes.py`, `test_entrypoint_recovery.py`, `test_governance_docs.py`, `test_healthcheck_pacs.py`, `test_pacs_cli.py`, `test_pacs_compose_files.py`, `test_readme_lint.py`, `test_wait_for_pacs.py`)
  - [`static-analysis.yml`](../.github/workflows/static-analysis.yml): `shellcheck`(`.github/actions/*/action.yml` 복합 액션 포함), `hadolint`, SHA256 검증된 `actionlint` 실행
  - [`doc-audit.yml`](../.github/workflows/doc-audit.yml): 해시 고정 Python 의존성(`--require-hashes --no-deps`) 및 40자 SHA 고정 액션을 사용해 `README.md`, `README.kr.md` 정책 검사 및 다이어그램을 검증합니다.
  - [`test-isolation.yml`](../.github/workflows/test-isolation.yml): `.github/actions/verify-image-hygiene`(`dpkg-manifest-<arch>.txt` 캡처), Trivy CVE 게이트(`CRITICAL,HIGH`) 및 SPDX SBOM을 포함한 공유 이미지를 한 번 빌드한 뒤 `scripts/ci_runtime_changes.py`로 변경 경로를 분류해 비기본 포트(`12012`), 동시/중단/`pacs-server-2`/절단 `index.dat`/재귀 `seed/` 저장 복구, conservative + realistic PixelData(`PIXEL_RANGE_CHECK=true` + C-GET), 단독 TLS 및 결합 `restricted + tls` 오버레이(역순 `tls + restricted` 배치, 제한 모드 `./pacs.sh echo`, `test-tls-serving` 내 mTLS `protocol-coverage` 포함), 4종 무손실 압축 구문(`jpeg-lossless`, `jpeg-ls-lossless`, `rle-lossless`, `deflated`), 제한 모드(부정/긍정), 동적 C-MOVE, `scripts/test-negative-verdicts.sh`, 라이브 `./pacs.sh` CLI 검사, 네이티브 `arm64` Trivy CVE 게이트·런타임 스모크(`test-arm64-smoke`) 등 `amd64`·`arm64` 격리 Docker 잡을 실행합니다.
  - [`security-scan.yml`](../.github/workflows/security-scan.yml): `main` 푸시, 주간 일정 및 수동 실행으로 네이티브 `amd64` + `arm64` `.github/actions/verify-image-hygiene` 위생 검증 및 `dpkg-manifest-<arch>.txt` 수집, Trivy `CRITICAL,HIGH` 스캔, SPDX SBOM 생성, 심각도 필터링(`limit-severities-for-sarif: true`)된 GitHub Code Scanning SARIF 업로드를 수행합니다.
  - [`release-image.yml`](../.github/workflows/release-image.yml): `v*` 태그 시 `verify-tag`(`VERSION`/`CHANGELOG.md`/`origin/main` 계보 사전 검증) 이후 네이티브 `amd64` + `arm64` 단일 빌드·`.github/actions/verify-image-hygiene`·`dpkg-manifest-<arch>.txt` 수집·Trivy 게이트·심각도 필터링된 Code Scanning SARIF(`trivy-dcmtk-docker-<arch>`) 업로드·SPDX SBOM(`release-evidence-<arch>`) 생성·멀티아키 OCI 매니페스트 배포 및 `actions/attest` 기반 GHCR SLSA provenance/SBOM 서명 증명을 발행합니다.

---

## 에코시스템 위치

`dcmtk-docker`는 14개 저장소로 구성된 kcenon 에코시스템에서 지원 인프라(`Infra`) 계층에 속하며, kcenon C++ 빌드 의존성이 없는 독립 Docker 테스트 환경입니다. `pacs_system`, `pacs_bridge`, `dicom_viewer`의 상호운용성 테스트 피어로 사용됩니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/ecosystem-self-dark.svg">
  <img src="assets/diagrams/ecosystem-self.svg" alt="kcenon 14개 저장소 에코시스템 토폴로지 내 dcmtk-docker 위치">
</picture>

전체 14개 저장소 목록은 [`ECOSYSTEM.md`](ECOSYSTEM.md)를 참조하세요.

---

## 초기 설계 아카이브

`debian:bookworm-slim`, DCMTK `3.6.7`, 초기 4개 컨테이너 초안을 다루던 `0.1.0` 시기의 조사 및 설계 문서는 [`docs/archive/`](archive/)에 보관되어 있습니다:

- [DCMTK 및 DICOM 프로토콜 조사](archive/01_research_dcmtk_dicom.md)
- [Docker 기반 접근 방식 조사](archive/02_research_docker_approaches.md)
- [시스템 아키텍처 설계 (0.1.0)](archive/03_architecture_design.md)
- [구현 작업 계획 (0.1.0)](archive/04_work_plan.md)
