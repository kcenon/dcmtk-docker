---
doc_id: "DCM-GUID-008"
doc_title: "사용 설명서 - dcmtk-docker"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "GUID"
---

# 사용 설명서 - dcmtk-docker

> DCMTK PACS Docker 통합 테스트 환경의 설치, CLI 조작, DICOM 작업, 보안 오버레이 및 문제 해결을 다루는 실무 사용 설명서입니다.
> 빠른 개요는 프로젝트 [README.kr.md](../README.kr.md)를 참조하세요.

> **언어:** [English](05_usage_guide.md) | **한국어**

---

## 목차

1. [사전 요구사항](#1-사전-요구사항)
2. [빠른 시작 및 기동 구조](#2-빠른-시작-및-기동-구조)
3. [서비스 관리 및 pacs.sh CLI](#3-서비스-관리-및-pacssh-cli)
4. [DICOM 핵심 작업 가이드](#4-dicom-핵심-작업-가이드)
5. [합성 테스트 데이터 및 PixelData 활용](#5-합성-테스트-데이터-및-pixeldata-활용)
6. [설정 및 무손실 압축 Transfer Syntax](#6-설정-및-무손실-압축-transfer-syntax)
7. [보안 오버레이 및 고급 시나리오](#7-보안-오버레이-및-고급-시나리오)
8. [문제 해결 및 일반적인 테스트 시나리오](#8-문제-해결-및-일반적인-테스트-시나리오)

---

## 1. 사전 요구사항

| 요구사항 | 최소 버전 | 확인 명령 |
|----------|-----------|-----------|
| Docker Engine | 20.10+ | `docker --version` |
| Docker Compose | V2 (내장) | `docker compose version` |
| 디스크 여유 공간 | ~200 MB | — |
| 호스트 포트 | 11112–11115 (기본값) | `lsof -iTCP:11112-11115 -sTCP:LISTEN` |

선택 사항 (호스트에서 직접 DICOM 명령을 실행할 경우):
- 로컬 DCMTK 도구 설치: `apt install dcmtk` (Linux) 또는 `brew install dcmtk` (macOS)

기본 게시 포트는 루프백 인터페이스(`PACS_BIND_ADDR=127.0.0.1`)에만 바인딩되므로, 별도로 변경하지 않는 한 외부 LAN이나 공용 네트워크에 노출되지 않습니다.

---

## 2. 빠른 시작 및 기동 구조

### 컨테이너 소비 방식 (3단계)

서명된 멀티아키텍처(`linux/amd64`, `linux/arm64`) 이미지가
`ghcr.io/kcenon/dcmtk-docker`에 게시되어 있으며, `/etc/dcmtk` 템플릿,
`/tests` 테스트 스위트, 역할 인식 `HEALTHCHECK`(`healthcheck-container.sh`)가
이미지에 내장되어 있습니다.

#### 1단계: 단일 컨테이너 보안 강화 `docker run`

Docker Compose 없이 단일 DICOM SCP를 즉시 실행합니다(`--read-only` 사용 시
비루트 `10001:10001` 프로세스가 시드와 `index.dat`를 쓸 수 있도록
`-v /dicom/db`를 함께 지정):

```bash
# 기본 PACS (ROLE=pacs-server)
docker run -d --name dcmtk-pacs \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/db \
  -p 127.0.0.1:11112:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0

# 독립 Store SCP 수신기 (ROLE=storescp)
docker run -d --name dcmtk-storescp \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/received \
  -e ROLE=storescp -e AE_TITLE=STORE_SCP -e STORAGE_DIR=/dicom/received \
  -p 127.0.0.1:11114:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0

# 독립 Modality Worklist SCP (ROLE=worklist)
docker run -d --name dcmtk-wlm \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m -v /dicom/worklist \
  -e ROLE=worklist -e AE_TITLE=DCMTK_WLM \
  -p 127.0.0.1:11115:11112 ghcr.io/kcenon/dcmtk-docker:v0.9.0
```

#### 2단계: 단일 Compose 파일 5개 서비스 기동 (저장소 복제 불필요)

GitHub Release에 첨부된 `docker-compose.standalone.yml`만 받아 바로 5개 서비스를
기동합니다(내장 `/etc/dcmtk`, `/tests` 및 네임드 볼륨 `testdata:/dicom/testdata` 사용):

```bash
curl -fsSLO https://github.com/kcenon/dcmtk-docker/releases/download/v0.9.0/docker-compose.standalone.yml
docker compose -f docker-compose.standalone.yml up -d --wait

# 사전 시딩된 아카이브 대상 내장 스위트 즉시 실행
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-echo.sh
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-find.sh
docker compose -f docker-compose.standalone.yml exec -T test-client /tests/test-get.sh
```

> **참고:** 초기 기동 직후 `pacs-server`에는 3개 스터디(13건)가 사전 색인되어
> 있으므로 `test-echo.sh`, `test-find.sh`, `test-move.sh`, `test-get.sh`,
> `test-worklist.sh`, `test-protocol-coverage.sh`는 바로 통과합니다.
> `test-store.sh`와 `test-all.sh`는 빈 PACS 아카이브가 필요하므로(`./pacs.sh test`는
> 자동 초기화) 독립 Compose에서는 `/dicom/db`를 0바이트 `.indexed` 마커로 비운 뒤
> 실행하세요.

#### 공급망 증명(Attestation) 검증

```bash
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker:v0.9.0 --owner kcenon
gh attestation verify oci://ghcr.io/kcenon/dcmtk-docker@<arch-digest> \
  --owner kcenon --predicate-type https://spdx.dev/Document
```

### 3단계: 저장소 복제 실행 (`pacs.sh`)

```bash
# 저장소 복제 및 이동
git clone https://github.com/kcenon/dcmtk-docker.git
cd dcmtk-docker

# 사전 빌드된 GHCR 이미지로 빠르게 기동 (로컬 C++ 빌드 생략)
./pacs.sh up --ghcr

# 또는 Dockerfile에서 로컬 빌드 (Dockerfile·patches/ 수정 시)
./pacs.sh up
```

`./pacs.sh up` 명령은 다음 순서로 동작합니다:
1. `.env` 파일이 없으면 `env.default`를 `.env`로 복사합니다.
2. 단일 멀티 스테이지 `Dockerfile` 이미지를 빌드하고 5개 서비스를 기동합니다.
3. 모든 SCP 서비스와 `test-client`의 합성 픽스처 생성이 `healthy` 상태가 될 때까지 대기합니다.
4. 서비스 상태, AE Title, 호스트 포트 표를 출력합니다.

> **참고:** `.env` 파일은 선택 사항입니다. `docker-compose.yml`은 모든 변수를 `${VAR:-default}` 형태로 보간하므로 `.env`가 없어도 기본값으로 `docker compose up -d --wait`를 직접 실행할 수 있습니다. `env.default`는 사용자 정의용 템플릿이며 Compose가 직접 읽지 않습니다.

### 환경 동작 검증

```bash
# 서비스 상태 확인
./pacs.sh status

# 예상 출력:
# SERVICE              STATUS       AE TITLE       PORT
# pacs-server          healthy      DCMTK_PACS     11112
# pacs-server-2        healthy      DCMTK_PAC2     11113
# storescp-receiver    healthy      STORE_SCP      11114
# mwl-server           healthy      DCMTK_WLM      11115
# test-client          healthy      TEST_SCU       -

# 전체 기본 테스트 스위트 실행
./pacs.sh test
```

### 기동 시 내부 초기화 흐름

1. 단일 이미지(`debian:trixie-slim` + DCMTK `3.6.9-*` + 원자적 파일명 예약 패치가 적용된 `/usr/local/bin/dcmqrscp`)가 빌드됩니다.
2. 5개 컨테이너가 `ROLE` 환경 변수에 따라 분기하여 시작됩니다:
   - `pacs-server`: `pacs-storage-recovery.sh`로 재귀 Part 10 스윕·`index.dat` 정합성 검증을 수행하고, `dcmqrscp-primary.cfg.template`을 허용 목록 `envsubst`(`0600`)로 렌더링하며, `/dicom/db/${AE_TITLE}/seed`에 시드 픽스처를 생성·색인(원자적 `.indexed` `sig=<sha256>` 기록)한 뒤 `dcmqrscp`를 실행합니다.
   - `pacs-server-2`: 동일한 스토리지 스윕/`index.dat` 검증과 `dcmqrscp-secondary.cfg.template` 렌더링 후 빈 아카이브 상태로 `dcmqrscp`를 실행합니다.
   - `storescp-receiver`: 수신 디렉터리(`/dicom/received`) 준비 후 `storescp`를 시작합니다.
   - `mwl-server`: `generate-worklist.sh`로 `.wl` 항목 및 필수 `lockfile`(원자적 `.worklist.sig`)을 생성한 뒤 `wlmscpfs`를 시작합니다.
   - `test-client`: 4개 SCP가 모두 `healthy`가 된 후 `./data`에 합성 테스트 데이터를 생성하고 `/tmp/dcmtk-test-client.ready`를 기록한 뒤 대기합니다.
3. 양쪽 PACS 헬스체크는 `/usr/local/bin/healthcheck-pacs.sh`가 담당하며, 실행 모드에 따라 허용 모드(`echoscu`), 제한 평문 모드(`nc -z`), mTLS 모드(`openssl s_client -verify_return_error` + SAN 검증)로 자동 적응합니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/multi-role-image-pattern-dark.svg">
  <img src="assets/diagrams/multi-role-image-pattern.svg" alt="단일 보안 강화 이미지와 ROLE 기반 컨테이너 디스패치 구조">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="dicom-net 브리지 네트워크 위 5개 서비스와 볼륨 토폴로지">
</picture>

---

## 3. 서비스 관리 및 pacs.sh CLI

### `pacs.sh` 전체 명령어 레퍼런스

| 명령 | 설명 |
|------|------|
| `./pacs.sh up [--ghcr \| --pull \| --build]` | `.env` 자동 준비, 서비스 기동 (`--ghcr` GHCR 이미지·`--no-build`, `--pull` 강제 풀, `--build` 로컬 빌드), 전체 `healthy` 대기 |
| `./pacs.sh down` | 모든 서비스 중지 (볼륨 보존) |
| `./pacs.sh status` | 서비스별 헬스 상태, AE Title, 게시 포트 표 출력 |
| `./pacs.sh test [suite]` | 테스트 스위트 실행 (`all`, `echo`, `store`, `find`, `move`, `get`, `pixeldata`, `transfer-syntax`, `load-smoke`, `concurrent-store`, `worklist`, `adhoc-peers`, `adhoc-cmove`, `protocol-coverage`, `tls`) |
| `./pacs.sh add-peer <name> <ae> <host> <port>` | `.env`의 `EXTRA_PEERS`에 동적 C-MOVE 목적지를 추가하고 양쪽 PACS 재기동 |
| `./pacs.sh logs [service]` | 전체 또는 지정 서비스 로그 실시간 조회 (`--tail`, `--since` 전달 가능) |
| `./pacs.sh shell` | `test-client` 컨테이너 대화형 bash 셸 접속 |
| `./pacs.sh reset` | 볼륨 초기화(`down -v`) 후 처음부터 재기동 |
| `./pacs.sh clean` | 컨테이너·로컬 이미지·볼륨·고아 컨테이너 모두 정리 |
| `./pacs.sh clean-data [--dry-run]` | 호스트 측 생성 DICOM 폴더(`ct`, `mr`, `cr`, `dicom-output`, `received`) 삭제 (`data/dicom-templates` 보존) |
| `./pacs.sh echo [host] [port] [called-ae] [calling-ae]` | 빠른 C-ECHO 연결 확인 (TLS·제한 오버레이·커스텀 `PACS_BIND_ADDR` 자동 대응) |
| `./pacs.sh version` | 현재 `dcmtk-docker` 버전 출력 |
| `./pacs.sh help` | CLI 도움말 및 예제 출력 |

> **참고:** `restricted-mode` 스위트는 `./pacs.sh test` 대상이 아니라 `docker-compose.restricted.yml` 오버레이와 함께 직접 실행합니다([7.2 Calling AE 화이트리스트](#72-calling-ae-화이트리스트-및-결합-오버레이) 참조).

### 오버레이 유지 규칙 (`COMPOSE_FILE`)

`pacs.sh`는 자체적으로 `-f` 옵션을 고정하지 않으므로, 오버레이를 켜려면 `COMPOSE_FILE`을 지정합니다:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.tls.yml ./pacs.sh up
```

Windows Git Bash 환경에서는 구분자로 `;`를 사용합니다(`COMPOSE_FILE='docker-compose.yml;docker-compose.tls.yml' ./pacs.sh up`).

스택 컨테이너가 이미 존재하는 동안:
- `up`, `reset`, `add-peer`는 `strict` 모드로 기존 컨테이너의 `com.docker.compose.project.config_files` 레이블을 읽어 활성화된 TLS·제한 오버레이가 유실되지 않게 유지합니다(서로 다른 오버레이로 섞였거나 파일이 누락된 경우 즉시 중단하여 설정 변조를 방지).
- `down`, `clean`은 `soft` 폴백으로 동작해 레이블 불일치가 있어도 정리 작업이 교착되지 않습니다.
- 오버레이 구성을 바꾸려면 먼저 `./pacs.sh down`으로 기존 컨테이너를 내린 뒤 새 `COMPOSE_FILE`로 시작하세요.

### 일상적인 Docker Compose 제어

```bash
# 특정 서비스만 기동 또는 재시작
docker compose up -d pacs-server test-client
docker compose restart pacs-server

# .env 변경 사항 반영(강제 재생성)
docker compose up -d --force-recreate

# 로그 최근 50줄 확인
docker compose logs --tail 50 pacs-server

# 모든 데이터 볼륨까지 포함해 중지
docker compose down -v
```

---

## 4. DICOM 핵심 작업 가이드

아래 `echoscu`, `storescu`, `findscu`, `movescu`, `getscu`, `dcmdump` 명령은 `test-client` 컨테이너 내부(`./pacs.sh shell`)에서 실행하는 기준입니다. 호스트에서 직접 실행하려면 명령 앞에 `docker compose exec test-client`를 붙이세요.

### 4.1 C-ECHO (연결 검증)

```bash
# 호스트에서 ./pacs.sh echo 사용 (.env의 PACS_BIND_ADDR 및 포트 자동 반영)
./pacs.sh echo                       # Primary PACS (기본 11112)
./pacs.sh echo localhost 11113       # Secondary PACS (DCMTK_PAC2)
./pacs.sh echo localhost 11114       # Store SCP Receiver (STORE_SCP)
./pacs.sh echo localhost 11115       # Modality Worklist (DCMTK_WLM)

# test-client 컨테이너 내부에서 직접 호출
echoscu -v -to 5 -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
echoscu -v -to 5 -aet TEST_SCU -aec DCMTK_PAC2 pacs-server-2 11112
echoscu -v -to 5 -aet TEST_SCU -aec STORE_SCP storescp-receiver 11112
echoscu -v -to 5 -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112
```

### 4.2 C-STORE (영상 아카이빙)

```bash
# 단일 DICOM 인스턴스 전송
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    pacs-server 11112 /dicom/testdata/ct/ct_pat001_1.dcm

# 생성된 전체 합성 스터디(CT/MR/CR) 전송
# 주의: /dicom/testdata/ 루트에는 비-DICOM 파일인 dicom-templates/*.dump가 있으므로
#       반드시 ct, mr, cr 하위 디렉터리를 지정하세요.
storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# 보조 PACS(DCMTK_PAC2)로 CT 시리즈만 전송
storescu -v -aet TEST_SCU -aec DCMTK_PAC2 \
    +sd +r pacs-server-2 11112 /dicom/testdata/ct/
```

### 4.3 C-FIND (조회)

`-k` 옵션에 값을 비워 두면 응답에 포함할 반환 키를 요청하고, `Key=Value` 형태를 주면 검색 조건으로 필터링합니다.

```bash
# 전체 스터디 조회 (Study Root: -S)
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="*" \
    -k PatientID \
    -k StudyDate \
    -k StudyDescription \
    -k StudyInstanceUID \
    -k NumberOfStudyRelatedSeries \
    -k NumberOfStudyRelatedInstances

# 환자 이름 와일드카드 및 날짜 범위 조회
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k PatientName="DOE*" \
    -k StudyDate="20240101-20240331" \
    -k StudyInstanceUID

# 시리즈 레벨 조회 (모달리티 필터링)
findscu -v -S -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=SERIES \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.2.1" \
    -k Modality="MR" \
    -k SeriesInstanceUID \
    -k SeriesDescription

# Patient Root (-P) 조회
findscu -v -P -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112 \
    -k QueryRetrieveLevel=PATIENT \
    -k PatientID="PAT001" \
    -k PatientName
```

> **주의:** `dcmqrscp`는 `STUDY` 레벨의 `ModalitiesInStudy` 필터를 무시하고 응답에서도 제외합니다. 모달리티별 검색이 필요하면 위 예제처럼 `SERIES` 레벨에서 `Modality` 키를 사용하세요.

### 4.4 C-MOVE (원격 전송 요청 및 동적 피어)

C-MOVE는 요청 연결과 별개로 PACS가 목적지 AE로 새 C-STORE 연결을 여는 2-어소시에이션 동작입니다. 따라서 목적지 AE가 PACS의 `HostTable`에 등록되어 있어야 합니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE 요청 및 C-STORE 서브오퍼레이션 전달 흐름">
</picture>

```bash
# 기본 등록된 storescp-receiver(STORE_SCP)로 스터디 전송
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem STORE_SCP \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

# 수신 결과 확인
ls -la /dicom/received/

# Primary PACS -> Secondary PACS(DCMTK_PAC2)로 전달
movescu -v -S -aet TEST_SCU -aec DCMTK_PACS -aem DCMTK_PAC2 \
    pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"
```

외부 DICOM 수신기나 뷰어를 템플릿 수정 없이 동적으로 C-MOVE 목적지에 추가하려면 호스트에서 `./pacs.sh add-peer`를 사용합니다(기본값 `EXTRA_PEERS_ALLOW_INBOUND=false`로 송신 목적지만 추가되며 제한 모드의 인바운드 화이트리스트는 확장하지 않습니다):

```bash
# 호스트에서 실행: 동적 C-MOVE 목적지 등록 및 PACS 자동 재기동
./pacs.sh add-peer my_viewer VIEWER_AE host.docker.internal 4242
```

### 4.5 C-GET (직접 수신)

C-GET은 별도 수신기(`storescp`)나 `HostTable` 목적지 등록 없이 현재 요청 중인 DICOM 어소시에이션 위에서 영상을 직접 내려받습니다. mTLS 환경에서도 `getscu`는 `+tls`를 지원하므로 암호화 수신에 적합합니다.

```bash
# Study Root(-S) C-GET으로 CT 스터디 전체를 /tmp/cget-out에 직접 수신
mkdir -p /tmp/cget-out
getscu -v -S -aet TEST_SCU -aec DCMTK_PACS \
    -od /tmp/cget-out pacs-server 11112 \
    -k QueryRetrieveLevel=STUDY \
    -k StudyInstanceUID="1.2.826.0.1.3680043.8.499.1.1"

ls -la /tmp/cget-out

# Patient Root(-P) C-GET으로 특정 환자(PAT001) 수신
mkdir -p /tmp/cget-patient
getscu -v -P -aet TEST_SCU -aec DCMTK_PACS \
    -od /tmp/cget-patient pacs-server 11112 \
    -k QueryRetrieveLevel=PATIENT \
    -k PatientID="PAT001"
```

### 4.6 Modality Worklist 조회

`mwl-server`(`wlmscpfs`, AE: `DCMTK_WLM`, 내부 포트 `11112`, 호스트 포트 `11115`)는 Q/R 합성 데이터와 동일한 환자 식별자를 공유하는 워크리스트 항목(`.wl`)을 제공합니다.

```bash
# 전체 예정 검사 항목 조회 (-W: Modality Worklist 정보 모델)
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0010,0020" \
    -k "0008,0050" \
    -k "0040,0100[0].0008,0060" \
    -k "0040,0100[0].0040,0001" \
    -k "0040,0100[0].0040,0002"

# 모달리티(CT) 기준 필터링
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0008,0060=CT"

# 예정 검사 시작일(ScheduledProcedureStepStartDate) 닫힌 범위 조회 (CT + MR 2건 반환)
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010" \
    -k "0040,0100[0].0040,0002=20240101-20240228"

# 환자 이름 와일드카드 및 AccessionNumber 필터링
findscu -v -W -aet TEST_SCU -aec DCMTK_WLM mwl-server 11112 \
    -k "0010,0010=DOE*" \
    -k "0040,0100[0].0008,0060"
```

### 4.7 DICOM 파일 검사

```bash
# Part 10 유효성 검사 (exit 0 = 정상 DICOM)
dcmftest /dicom/testdata/ct/ct_pat001_1.dcm

# 전체 태그 덤프
dcmdump /dicom/testdata/ct/ct_pat001_1.dcm

# 주요 태그 및 값 길이(+L)만 선택 출력
dcmdump +L +P TransferSyntaxUID +P PatientName +P StudyInstanceUID +P Modality \
    /dicom/testdata/ct/ct_pat001_1.dcm
```

---

## 5. 합성 테스트 데이터 및 PixelData 활용

### 자동 생성되는 기본 픽스처

`GENERATE_TEST_DATA=true`(기본값)일 때 [fixture-manifest.sh](../scripts/fixture-manifest.sh)를 단일 진실 공급원으로 하여 다음 3개 스터디(총 13개 인스턴스)가 생성됩니다. 기본 `OID_ROOT`는 `1.2.826.0.1.3680043.8.499`입니다.

| 환자명 | PatientID | 모달리티 | Study UID | 시리즈 | 인스턴스 수 |
|--------|-----------|----------|-----------|--------|-------------|
| `DOE^JOHN` | `PAT001` | `CT` | `{OID_ROOT}.1.1` | 1 (`Axial 5mm`) | 5 |
| `SMITH^JANE` | `PAT002` | `MR` | `{OID_ROOT}.2.1` | 2 (`T1 Axial`, `T2 Axial`) | 3 + 3 |
| `WANG^LEI` | `PAT003` | `CR` | `{OID_ROOT}.3.1` | 1 (`Chest`) | 2 |

### 선택적 합성 `PixelData` 활성화

기본값(`GENERATE_PIXEL_DATA=false`)은 네트워크(DIMSE) 검증용 메타데이터만 생성합니다. 뷰어 렌더링이나 디코딩 파이프라인 테스트가 필요하면 `GENERATE_PIXEL_DATA=true`를 설정하세요.

| 프로파일 (`PIXEL_DATA_PROFILE`) | CT 크기 | MR 크기 | CR 크기 | 패턴 특징 |
|---------------------------------|---------|---------|---------|-----------|
| `conservative` (기본) | 128 × 128 | 128 × 128 | 224 × 224 | CT 7단계 부호 있는 HU(-1000..1000), MR 4단계 12-bit, CR 흉부 실루엣 14-bit |
| `realistic` | 512 × 512 | 256 × 256 | 1024 × 1024 | 실해상도 렌더링·메모리/전송 부하 검증용 |

```bash
# conservative 프로파일로 PixelData 생성 후 렌더링 테스트
GENERATE_PIXEL_DATA=true docker compose up -d --wait
./pacs.sh test pixeldata

# realistic 프로파일 또는 특정 모달리티 크기만 개별 재정의
PIXEL_DATA_PROFILE=realistic GENERATE_PIXEL_DATA=true docker compose up -d --wait
GENERATE_PIXEL_DATA=true CR_PIXEL_ROWS=512 CR_PIXEL_COLS=512 docker compose up -d --wait
```

설정이 바뀌면 `pacs-server`의 `.indexed` 서명과 `test-client` 생성기가 자동으로 기존 시드를 교체하므로 수동 삭제 없이 재기동만으로 반영됩니다.

### 사용자 정의 DICOM 파일 추가 및 생성

직접 보유한 `.dcm` 파일은 자동 관리 폴더(`ct/`, `mr/`, `cr/`)와 분리된 하위 폴더(예: `data/custom/`)에 배치하세요:

```bash
mkdir -p data/custom
cp /path/to/your/*.dcm data/custom/

# 해당 폴더만 PACS로 전송
docker compose exec test-client \
    storescu -v -aet TEST_SCU -aec DCMTK_PACS \
    +sd +r pacs-server 11112 /dicom/testdata/custom/
```

`dump2dcm`으로 텍스트 덤프에서 테스트용 `.dcm`을 직접 제작할 수도 있습니다([05_usage_guide.md](05_usage_guide.md#creating-custom-test-data) 참조). 생성된 호스트 데이터를 정리할 때는 소스 템플릿(`data/dicom-templates/`)을 보존하는 `./pacs.sh clean-data`를 사용하세요:

```bash
./pacs.sh clean-data --dry-run   # 삭제 대상만 미리 확인
./pacs.sh clean-data             # 생성 데이터만 안전 삭제
```

### 외부(비-DCMTK) PACS 대상 테스트

모든 테스트 스크립트가 `OID_ROOT`와 `PACS_*` 환경 변수를 참조하므로, 코드를 수정하지 않고 외부 PACS 호환성을 검증할 수 있습니다:

1. 기존 임상/테스트 데이터와 충돌하지 않는 고유 `OID_ROOT`(예: `1.2.3.myorg.test`)를 지정해 합성 데이터를 생성합니다.
2. 생성된 `ct/`, `mr/`, `cr/` 폴더를 대상 PACS에 `storescu`로 적재합니다.
3. `PACS_HOST`, `PACS_PORT`, `PACS_AE_TITLE`, `OID_ROOT`를 대상 서버 값으로 지정해 `tests/test-find.sh`, `tests/test-get.sh`, `tests/test-protocol-coverage.sh` 등을 실행합니다.

---

## 6. 설정 및 무손실 압축 Transfer Syntax

### 환경 변수와 볼륨 구성

모든 환경 변수 기본값과 설명은 [09_configuration.md](09_configuration.md#environment-variables)가 단일 기준입니다. 주요 영속 볼륨 및 바인드 마운트는 다음과 같습니다:

| 볼륨 / 마운트 | 컨테이너 경로 | 용도 |
|---------------|---------------|------|
| `pacs-data` | `/dicom/db` (`pacs-server`, `test-client` `:ro`) | Primary PACS 아카이브(`index.dat`, `seed/`, 저장 `.dcm`) |
| `pacs2-data` | `/dicom/db` (`pacs-server-2`, `test-client` `:ro`) | Secondary PACS 아카이브 |
| `received-data` | `/dicom/received` (`storescp-receiver`, `test-client`) | C-MOVE 수신 결과 및 무결성 검증 |
| `worklist-data` | `/dicom/worklist` (`mwl-server`) | 생성된 MWL `.wl` 및 `lockfile` |
| `./config` (바인드) | `/etc/dcmtk:ro` (양쪽 PACS) | `dcmqrscp` 설정 템플릿 |
| `./data` (바인드) | `/dicom/testdata` (`test-client`) | 참조 덤프 템플릿 및 합성/커스텀 DICOM 파일 |
| `./tests` (바인드) | `/tests:ro` (`test-client`) | 통합 테스트 스크립트 |

### 무손실 압축 Transfer Syntax 프리셋 4종

기본값(`DICOM_TRANSFER_SYNTAX=uncompressed`)은 비압축 3종(Explicit VR LE, Implicit VR LE, Explicit VR BE)을 수락합니다. 무손실 압축 협상이 필요하면 아래 프리셋 중 하나를 `.env`에 설정하고 컨테이너를 재생성하세요.

| 프리셋 | Transfer Syntax UID | 인코더 / 디코더 | 수신 / 송신 플래그 |
|--------|---------------------|-----------------|-------------------|
| `jpeg-lossless` | `1.2.840.10008.1.2.4.70` | `dcmcjpeg +e1` / `dcmdjpeg` | `+xs` / `-xs` |
| `jpeg-ls-lossless` | `1.2.840.10008.1.2.4.80` | `dcmcjpls +el` / `dcmdjpls` | `+xt` / `-xt` |
| `rle-lossless` | `1.2.840.10008.1.2.5` | `dcmcrle` / `dcmdrle` | `+xr` / `-xr` |
| `deflated` | `1.2.840.10008.1.2.1.99` | `dcmconv +td` / `dcmconv +te` | `+xd` / `-xd` |

```bash
# 예: Deflated Explicit VR Little Endian 수신 + 송신 C-MOVE 활성화 및 검증
DICOM_TRANSFER_SYNTAX=deflated \
DICOM_MOVE_TRANSFER_SYNTAX=deflated \
GENERATE_PIXEL_DATA=true \
    docker compose up -d --wait

./pacs.sh test transfer-syntax
```

> **제약사항:** DCMTK 3.6.9의 `dcmqrscp`는 저장된 압축 PixelData를 C-MOVE 시 비압축으로 트랜스코딩하지 않습니다. 압축 객체를 C-MOVE로 회수하려면 `DICOM_MOVE_TRANSFER_SYNTAX`를 저장 인코딩과 일치시켜야 하며, JPEG 2000 코덱은 포함되지 않습니다([08_test_suite.md](08_test_suite.md#transfer-syntax-compatibility) 참조).

---

## 7. 보안 오버레이 및 고급 시나리오

### 7.1 상호 TLS (`docker-compose.tls.yml`)

TLS 오버레이는 OpenSSL이 링크된 `pacs-server`, `pacs-server-2`, `storescp-receiver` 3개 서비스에 상호 인증 mTLS(`+tls` / `+cf` / `-rc`)를 적용합니다. `scripts/gen-certs.sh`가 `flock` 하에 임시 CA로 X.509 v3 인증서(SAN/KU/EKU)를 발급하고 `ca-key.pem`을 즉시 파기하며, `server-key.pem`(`0600`)은 서버 볼륨(`tls-certs`)에 격리하고 `test-client`에는 클라이언트 인증서 볼륨(`tls-client-certs`)만 읽기 전용으로 마운트합니다.

```bash
# TLS 오버레이 기동 및 검증
COMPOSE_FILE=docker-compose.yml:docker-compose.tls.yml ./pacs.sh up
./pacs.sh test tls
./pacs.sh test protocol-coverage   # mTLS 위에서 C-ECHO/STORE/FIND/GET 프로토콜 검증

# test-client 내부에서 mTLS C-ECHO 직접 실행
docker compose -f docker-compose.yml -f docker-compose.tls.yml exec test-client \
    echoscu +tls /dicom/certs/client-key.pem /dicom/certs/client-cert.pem \
    +cf /dicom/certs/ca-cert.pem -rc \
    -aet TEST_SCU -aec DCMTK_PACS pacs-server 11112
```

- DCMTK 3.6.9에서 송신 C-MOVE 서브어소시에이션, `movescu`, `mwl-server`(`wlmscpfs`)는 평문으로 동작합니다.
- 활성 TLS 스택에서 평문 전용 스위트(`./pacs.sh test all`, `store`, `move` 등)를 실행하면 `./pacs.sh test`가 즉시 안내 메시지와 함께 차단합니다. 평문 스택으로 되돌리려면 `./pacs.sh down` 후 기본 Compose로 다시 시작하세요.
- PACS 없이 독립적으로 `storescp +tls` 런타임과 인증서 수명주기를 확인하려면 다음 명령을 사용합니다:

```bash
docker compose run --rm --no-deps -e ROLE=custom \
    -e GENERATE_TEST_DATA=false test-client /tests/test-tls-runtime.sh
```

### 7.2 Calling AE 화이트리스트 및 결합 오버레이

기본 템플릿은 테스트 편의를 위해 `Peers = ANY`를 사용합니다. `docker-compose.restricted.yml` 오버레이는 양쪽 PACS를 `Peers = all_peers` 화이트리스트로 전환하고 Docker DNS 역조회(PTR) 일치를 위해 `container_name`을 고정합니다.

```bash
# 제한 모드 단독 기동 및 미등록 Calling AE 거부 테스트
docker compose -f docker-compose.yml -f docker-compose.restricted.yml up -d --wait
docker compose -f docker-compose.yml -f docker-compose.restricted.yml \
    exec test-client bash /tests/test-restricted-mode.sh

# 제한 모드 + mTLS 결합 (두 오버레이의 -f 순서는 어느 쪽이든 동일하게 동작)
docker compose -f docker-compose.yml -f docker-compose.restricted.yml -f docker-compose.tls.yml \
    up -d --wait
```

> **주의:** 제한 모드는 두 PACS(`dcmqrscp`)의 인바운드 연결만 통제합니다. `storescp-receiver`와 `mwl-server`는 모든 모드에서 Calling AE 화이트리스트를 지원하지 않으므로 비격리 네트워크에서는 방화벽/VLAN/TLS 리버스 프록시로 경계를 보호하세요([10_security.md](10_security.md) 참조).

### 7.3 다중 PACS 전달, 제3 노드 확장 및 외부 서버 연동

**`ROLE=custom` 일회성 명령 실행:**

```bash
docker compose run --rm -e ROLE=custom test-client \
    dcmdump /dicom/testdata/ct/ct_pat001_1.dcm
```

**외부 Orthanc와 상호운용 테스트** (`dcmtk-docker_dicom-net` 네트워크 합류):

```bash
docker run -d --name orthanc \
    --network dcmtk-docker_dicom-net \
    -p 8042:8042 -p 4242:4242 \
    jodogne/orthanc

# 합성 CT 스터디를 Orthanc로 전송
docker compose exec test-client \
    storescu -v +sd -aet TEST_SCU -aec ORTHANC orthanc 4242 /dicom/testdata/ct/

# Orthanc에 TEST_SCU 모달리티 등록 후 C-FIND 조회
curl -u orthanc -X PUT http://localhost:8042/modalities/TEST_SCU \
    -d '{"AET": "TEST_SCU", "Host": "test-client", "Port": 104}'
docker compose exec test-client \
    findscu -v -S -aet TEST_SCU -aec ORTHANC orthanc 4242 \
    -k QueryRetrieveLevel=STUDY -k PatientName="*" -k StudyInstanceUID
```

제3 PACS 노드(`pacs-server-3`) 비루트 하드닝 Compose 확장 예제는 [05_usage_guide.md](05_usage_guide.md#adding-additional-pacs-nodes)를 참조하세요.

### 7.4 부하 테스트, 복구 검증 및 성능 튜닝

```bash
# 병렬 부하 스모크 테스트 (컨테이너 재생성 없이 환경 변수 즉시 전달)
LOAD_SMOKE_PARALLEL=4 LOAD_SMOKE_REPEAT=3 ./pacs.sh test load-smoke

# 격리된 스택에서 동시 저장·재시작·SIGKILL·손상 격리·재시딩 전체 복구 검증
bash scripts/test-storage-recovery.sh
```

| 튜닝 변수 | 기본값 | 용도 및 주의사항 |
|-----------|--------|------------------|
| `MAX_PDU_SIZE` | `16384` | 단일 PDU 최대 바이트 (`65536` / `131072`로 대용량 처리량 조정) |
| `MAX_ASSOCIATIONS` | `16` | 동시 허용 DICOM 어소시에이션 수 (증가 시 `DICOM_MEM_LIMIT` 함께 검토) |
| `MAX_STUDIES` | `200` | `AETable` 최대 보관 스터디 수 (초과 시 가장 오래된 스터디 FIFO 축출) |
| `MAX_BYTES_PER_STUDY` | `1024mb` | 스터디당 최대 바이트 (초과 단일 객체는 `0xA700` `OutOfResources` 거부) |

### 7.5 CI/CD 파이프라인 연동

> **공급망 권장사항:** 외부 워크플로에 도입할 때는 `actions/checkout`과 `actions/upload-artifact`를 태그 대신 전체 40자 커밋 SHA로 고정하고, `dcmtk-docker` `ref:` 역시 태그된 릴리스(예: `v0.9.0`)로 핀닝하세요.

```yaml
name: PACS Integration Tests

on: [push, pull_request]

jobs:
  pacs-tests:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@<40-char-commit-sha>
        with:
          repository: kcenon/dcmtk-docker
          ref: v0.9.0
          path: dcmtk-docker

      - name: Start PACS environment (prebuilt GHCR image)
        working-directory: dcmtk-docker
        run: ./pacs.sh up --ghcr

      - name: Run DICOM tests
        working-directory: dcmtk-docker
        run: ./pacs.sh test

      - name: Cleanup
        if: always()
        working-directory: dcmtk-docker
        run: ./pacs.sh clean
```

---

## 8. 문제 해결 및 일반적인 테스트 시나리오

### 빠른 4단계 진단

```bash
# 1. 모든 컨테이너가 healthy 상태인지 확인
./pacs.sh status

# 2. 오류 로그 확인
./pacs.sh logs --tail 50

# 3. DICOM C-ECHO 연결 확인
./pacs.sh echo

# 4. 렌더링된 dcmqrscp 설정 확인
docker compose exec pacs-server cat /tmp/dcmqrscp.cfg
```

### 자주 발생하는 문제와 해결 방법

- **연결 거부 (`Connection refused`)**: `./pacs.sh status`에서 서비스가 `healthy`인지 확인하고, 컨테이너 간 호출 시에는 호스트 포트(`11113` 등)가 아닌 내부 포트(`DICOM_PORT`, 기본 `11112`)를 사용하세요.
- **어소시에이션 거부 (`Association rejected`)**: DICOM AE Title은 대소문자를 엄격히 구분합니다(`DCMTK_PACS` vs `dcmtk_pacs`). 제한 모드에서는 호출자의 AE Title과 Docker 호스트명(PTR)이 모두 `all_peers`에 일치해야 합니다.
- **C-FIND 결과가 0건**: `docker compose exec pacs-server ls -la /dicom/db/DCMTK_PACS/`로 데이터와 `index.dat`를 확인하고, 비어 있다면 다음 명령으로 수동 적재하세요:
  ```bash
  docker compose exec test-client \
      storescu -v -aet TEST_SCU -aec DCMTK_PACS \
      +sd +r pacs-server 11112 \
      /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr
  ```
- **C-MOVE 목적지 미등록**: `docker compose exec pacs-server grep -A 10 HostTable /tmp/dcmqrscp.cfg`로 `-aem` 대상이 등록되어 있는지 확인하고, 필요 시 `./pacs.sh add-peer`로 추가하세요.
- **Transfer Syntax 협상 오류**: 수신 측이 지원하지 않는 압축 파일은 전송 전 디코딩하세요(`deflated`는 `dcmconv +te`, JPEG은 `dcmdjpeg`, JPEG-LS는 `dcmdjpls`, RLE는 `dcmdrle`). 자세한 내용은 [11_troubleshooting.md](11_troubleshooting.md)를 참조하세요.
- **호스트 포트 충돌**: `.env`에서 `PACS1_HOST_PORT=21112` 등으로 호스트 매핑 포트만 변경한 뒤 `docker compose up -d`로 재적용합니다.
- **상세 디버그 로그**: `.env`에 `LOG_LEVEL=debug`를 설정하고 `docker compose up -d --force-recreate pacs-server` 후 `./pacs.sh logs pacs-server`로 DIMSE 메시지를 추적합니다. 전체 초기화가 필요하면 `./pacs.sh reset`을 실행하세요.

### 목적별 권장 테스트 실행

```bash
./pacs.sh test                    # 기본 전체 스위트 (test-all.sh)
./pacs.sh test echo               # 4개 SCP 연결성 확인
./pacs.sh test get                # C-GET 직접 수신 및 PixelData SHA-256 검증
./pacs.sh test worklist           # MWL 조회 (전체·모달리티·날짜 범위·와일드카드)
./pacs.sh test protocol-coverage  # 복합 IOD·UTF-8·PDU·C-FIND-CANCEL·저장소 쿼터 경계
```

세부 테스트 구조와 검증 기준은 [08_test_suite.md](08_test_suite.md), 외부 시스템(뷰어·모달리티·게이트웨이·자체 PACS)과의 엔드투엔드 연동 테스트 절차는 [13_pacs_integration_testing.kr.md](13_pacs_integration_testing.kr.md) ([English](13_pacs_integration_testing.md)), `index.dat` 복구 메커니즘은 [06_dcmqridx_behavior.md](06_dcmqridx_behavior.md), 아키텍처 상세는 [ARCHITECTURE.kr.md](ARCHITECTURE.kr.md)를 참조하세요.
