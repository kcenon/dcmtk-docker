---
doc_id: "DCM-INTR-003"
doc_title: "PACS 연동 테스트 가이드 - dcmtk-docker"
doc_version: "1.0.0"
doc_date: "2026-12-28"
doc_status: "Released"
project: "dcmtk-docker"
category: "INTR"
---

# PACS 연동 테스트 가이드 - dcmtk-docker

> 외부 DICOM 애플리케이션, 의료 영상 뷰어, 모달리티, HL7/FHIR 게이트웨이 및
> 자체 PACS 서버가 `dcmtk-docker`를 결정론적 DIMSE 테스트 피어로 활용하여
> 엔드투엔드 PACS 연동 테스트를 수행하기 위한 실무 가이드입니다.

> **언어:** [English](13_pacs_integration_testing.md) | **한국어**

---

## 목차

1. [개요 및 서비스 엔드포인트 계약](#1-개요-및-서비스-엔드포인트-계약)
2. [연동 토폴로지 선택 가이드](#2-연동-토폴로지-선택-가이드)
3. [결정론적 사전 적재 데이터셋 및 MWL 계약](#3-결정론적-사전-적재-데이터셋-및-mwl-계약)
4. [역할별 SUT 연동 테스트 플레이북](#4-역할별-sut-연동-테스트-플레이북)
5. [무손실 압축, 보안 오버레이 및 경계·오류 테스트](#5-무손실-압축-보안-오버레이-및-경계오류-테스트)
6. [테스트 케이스 간 결정론적 상태 격리](#6-테스트-케이스-간-결정론적-상태-격리)
7. [자동화 CI/CD 파이프라인 통합](#7-자동화-cicd-파이프라인-통합)
8. [외부 연동 문제 해결 매트릭스](#8-외부-연동-문제-해결-매트릭스)

---

## 1. 개요 및 서비스 엔드포인트 계약

[05_usage_guide.kr.md](05_usage_guide.kr.md)가 `dcmtk-docker` 자체의 설치와
조작 방법을 설명한다면, 이 문서는 **외부 테스트 대상 시스템(SUT, System Under
Test)** — 예를 들어 의료 영상 뷰어(`dicom_viewer`), HL7/FHIR 워크리스트
게이트웨이(`pacs_bridge`), 자체 PACS 서버·라우터(`pacs_system`), 또는
DCMTK·dcm4che·pynetdicom·fo-dicom 기반 애플리케이션 — 을 `dcmtk-docker`의
5-서비스 스택과 연동하여 검증하는 전체 절차를 다룹니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/docker-network-topology-dark.svg">
  <img src="assets/diagrams/docker-network-topology.svg" alt="dcmtk-docker 5개 서비스 Docker 네트워크 및 스토리지 토폴로지">
</picture>

### 서비스 엔드포인트 요약

| 서비스 | 기본 AE Title | 호스트 엔드포인트 (`PACS_BIND_ADDR=127.0.0.1`) | `dicom-net` 내부 엔드포인트 | 지원 DIMSE 서비스 |
|--------|---------------|------------------------------------------------|-----------------------------|-------------------|
| `pacs-server` | `DCMTK_PACS` | `127.0.0.1:11112` | `pacs-server:11112` | C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET (사전 적재 아카이브) |
| `pacs-server-2` | `DCMTK_PAC2` | `127.0.0.1:11113` | `pacs-server-2:11112` | C-ECHO, C-STORE, C-FIND, C-MOVE, C-GET (초기 빈 상태; 다중 PACS 피어) |
| `storescp-receiver` | `STORE_SCP` | `127.0.0.1:11114` | `storescp-receiver:11112` | C-ECHO, C-STORE (C-MOVE 목적지 / 독립 수신기) |
| `mwl-server` | `DCMTK_WLM` | `127.0.0.1:11115` | `mwl-server:11112` | C-ECHO, Modality Worklist C-FIND (`-W`) |
| `test-client` | `TEST_SCU` | *(호스트 포트 미게시)* | `test-client` | 대화형 SCU 도구 및 내장 테스트 스위트 |

### 연동 설계 전 반드시 확인할 범위와 경계

- **기본 루프백 전용 바인딩**: 모든 게시 포트는 `PACS_BIND_ADDR=127.0.0.1`에만
  바인딩됩니다. 다른 호스트에서 접속해야 하는 경우가 아니라면 `0.0.0.0`으로
  열지 마세요(상세 보안 경계는 [10_security.md](10_security.md) 참조).
- **클래식 DIMSE + MWL 전용**: `dcmtk-docker`는 클래식 DIMSE(`C-ECHO`,
  `C-STORE`, `C-FIND`, `C-MOVE`, `C-GET`), Modality Worklist(`wlmscpfs`), 선택적
  무손실 압축 Transfer Syntax, AE 화이트리스트 및 수신 mTLS를 제공합니다.
  DICOMweb(WADO-RS/QIDO-RS/STOW-RS), MPPS, Storage Commitment, JPEG 2000
  트랜스코딩은 지원하지 않습니다.
- **준비 상태(Readiness) 선행 확인**: 외부 SUT 테스트를 시작하기 전에 반드시
  `./pacs.sh up`(또는 `docker compose up -d --wait`) 완료 후 `./pacs.sh status`에서
  5개 컨테이너가 모두 `healthy`인지 확인하세요. `pacs-server`는 시드 데이터
  생성 및 `dcmqridx` 색인이 끝난 뒤에야 `11112` 포트를 엽니다.

---

## 2. 연동 토폴로지 선택 가이드

SUT의 실행 위치(호스트 프로세스 vs 컨테이너)와 `C-MOVE` 콜백 필요 여부에 따라
다음 3가지 연동 토폴로지 중 하나를 선택합니다.

### 2.1 토폴로지 A — 호스트 프로세스 SUT → 루프백 포트 (`127.0.0.1:11112-11115`)

호스트에서 직접 실행되는 테스트 러너(`ctest`, `pytest`, `mvn test`,
`cargo test`, `dotnet test`)가 모든 DICOM 어소시에이션을 아웃바운드로
개시(`C-ECHO`, `C-STORE`, `C-FIND`, `C-GET`, MWL)할 때 가장 간단합니다.

```bash
# 1. PACS 스택 기동 및 헬스 대기
./pacs.sh up

# 2. SUT 테스트 스위트에 연결 파라미터 주입
export SUT_PACS_HOST=127.0.0.1
export SUT_PACS_PORT=11112
export SUT_PACS_AE=DCMTK_PACS
export SUT_PACS2_PORT=11113
export SUT_PACS2_AE=DCMTK_PAC2
export SUT_STORESCP_PORT=11114
export SUT_STORESCP_AE=STORE_SCP
export SUT_MWL_PORT=11115
export SUT_MWL_AE=DCMTK_WLM
export SUT_CALLING_AE=MY_SUT_SCU

# 3. 호스트 측 빠른 연결 확인 (로컬 DCMTK 설치 시)
echoscu -v -aet "${SUT_CALLING_AE}" -aec "${SUT_PACS_AE}" "${SUT_PACS_HOST}" "${SUT_PACS_PORT}"
```

**장점**: SUT에 별도 Docker 설정이 필요 없고 Linux·macOS·Windows에서 동일하게
동작합니다. `C-ECHO`, `C-STORE`, `C-FIND`, `C-GET`, MWL 및 호스트 mTLS
연동(5.2절의 클라이언트 인증서 추출 후)을 모두 지원합니다.

### 2.2 토폴로지 B — 컨테이너화된 SUT를 `dicom-net`에 합류

SUT가 이미 컨테이너로 패키징되어 있거나, Linux CI 러너에서 NAT 문제 없이
양방향 `C-MOVE` 콜백을 테스트하거나, 역방향 DNS(PTR) 검사가 필요한 제한
모드(`docker-compose.restricted.yml`, 5.3절)를 테스트할 때 권장합니다.

```bash
# 1. dcmtk-docker가 생성한 정확한 Docker 브리지 네트워크 이름 확인
docker network ls --filter name=dicom-net --format '{{.Name}}'
# 기본 저장소 디렉터리(dcmtk-docker) 기준: dcmtk-docker_dicom-net
```

외부 테스트 컨테이너를 해당 네트워크에 직접 연결합니다:

```bash
docker run --rm \
  --network dcmtk-docker_dicom-net \
  --hostname sut-client \
  --name sut-client \
  -e PACS_HOST=pacs-server \
  -e PACS_PORT=11112 \
  -e PACS_AE=DCMTK_PACS \
  -e MWL_HOST=mwl-server \
  -e MWL_PORT=11112 \
  -e MWL_AE=DCMTK_WLM \
  my-sut-image:test
```

또는 SUT 측 `docker-compose.test.yml`에서 외부 네트워크로 참조합니다:

```yaml
services:
  sut-runner:
    image: my-sut-image:test
    hostname: sut-client
    container_name: sut-client
    environment:
      PACS_HOST: pacs-server
      PACS_PORT: "11112"
      PACS_AE: DCMTK_PACS
      PACS2_HOST: pacs-server-2
      PACS2_PORT: "11112"
      PACS2_AE: DCMTK_PAC2
      MWL_HOST: mwl-server
      MWL_PORT: "11112"
      MWL_AE: DCMTK_WLM
    networks:
      - dicom-net

networks:
  dicom-net:
    external: true
    name: dcmtk-docker_dicom-net
```

**주의**: `dicom-net` 내부에서는 모든 SCP가 호스트 매핑 포트(`11113`,
`11114`, `11115`)가 아니라 **내부 `DICOM_PORT`(기본 `11112`)**로 수신합니다.

### 2.3 토폴로지 C — 양방향 `C-MOVE` 서브 어소시에이션 콜백

`C-MOVE`는 요청을 받은 PACS 서버(`pacs-server`)가 `HostTable`에 등록된
목적지 AE Title(`-aem`)로 **새로운 아웃바운드 TCP 연결**을 열어 `C-STORE`로
영상을 밀어 보내는 구조입니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/diagrams/dimse-cmove-flow-dark.svg">
  <img src="assets/diagrams/dimse-cmove-flow.svg" alt="DIMSE C-MOVE 조회 및 아웃바운드 C-STORE 서브 어소시에이션 흐름">
</picture>

#### 방식 C1: `dicom-net` 내부의 SUT 수신기 사용 (Linux 및 CI 권장)

SUT의 C-STORE SCP 수신기를 `dicom-net` 위에 띄운 뒤(예: 호스트명 `sut-scp`,
포트 `4242`, AE `SUT_SCP`) `./pacs.sh add-peer`로 동적 등록합니다:

```bash
./pacs.sh add-peer sut_scp SUT_SCP sut-scp 4242
```

렌더링된 `HostTable`에 정상 반영되었는지 확인합니다:

```bash
docker compose exec pacs-server grep -A 10 "HostTable BEGIN" /tmp/dcmqrscp.cfg
```

이제 `-aem SUT_SCP`로 `C-MOVE`를 요청하면 `pacs-server`가 Docker 내부 DNS를
통해 `sut-scp:4242`로 직접 접속합니다.

#### 방식 C2: 호스트 머신의 SUT 수신기 사용 (macOS/Windows vs Linux 차이)

- **macOS / Windows (Docker Desktop)**: 컨테이너 내부에서
  `host.docker.internal`이 자동으로 호스트로 해석됩니다. 호스트 SUT 수신기를
  `4242` 포트(`0.0.0.0` 바인딩)로 띄운 뒤 등록합니다:
  ```bash
  ./pacs.sh add-peer sut_host SUT_HOST host.docker.internal 4242
  ```
- **Linux Docker Engine (GitHub Actions Ubuntu 러너 포함)**: Linux Docker
  Engine은 기본적으로 컨테이너에 `host.docker.internal`을 주입하지 않습니다.
  로컬 오버라이드 파일(예: `docker-compose.host-gateway.yml`)을 추가하세요:
  ```yaml
  services:
    pacs-server:
      extra_hosts:
        - "host.docker.internal:host-gateway"
    pacs-server-2:
      extra_hosts:
        - "host.docker.internal:host-gateway"
  ```
  호스트 SUT 수신기를 `127.0.0.1:4242`가 아닌 **`0.0.0.0:4242`**로 바인딩하고
  (`dicom-net` 브리지 서브넷의 인바운드 트래픽을 호스트 방화벽에서 허용),
  오버라이드로 기동한 뒤 피어를 등록합니다:
  ```bash
  docker compose -f docker-compose.yml -f docker-compose.host-gateway.yml up -d --wait
  ./pacs.sh add-peer sut_host SUT_HOST host.docker.internal 4242
  ```
  `./pacs.sh add-peer`는 컨테이너 라벨을 읽어 활성 `-f` 오버라이드 목록을
  자동으로 유지한 채 PACS를 재시작합니다.

> **실무 팁:** SUT가 별도 인바운드 포트를 열지 않고 영상 조회·다운로드만
> 검증해도 된다면, 요청 연결을 그대로 재사용하고 mTLS도 지원하는 **`C-GET`**을
> 사용하거나, 내장 수신기(`-aem STORE_SCP`)로 `C-MOVE`한 뒤
> `storescp-receiver:/dicom/received`를 검증하는 편이 훨씬 단순합니다.

---

## 3. 결정론적 사전 적재 데이터셋 및 MWL 계약

`GENERATE_TEST_DATA=true`(기본값)일 때 `pacs-server`는
[scripts/fixture-manifest.sh](../scripts/fixture-manifest.sh)에 정의된
3개 스터디 / 13개 인스턴스를 자동 생성·색인하며, `mwl-server`는 동일한 환자
식별자를 사용하는 Modality Worklist 항목을 함께 제공합니다.
반면 `pacs-server-2`는 의도적으로 **빈 상태**(`GENERATE_TEST_DATA=false`)로
시작하므로 다중 PACS 전달이나 빈 아카이브 대상 저장 테스트에 바로 활용할 수
있습니다.

### 사전 적재 스터디 계약 (`OID_ROOT=1.2.826.0.1.3680043.8.499`)

| Patient ID | Patient Name | 성별 | 모달리티 | Accession | Study Date | Study Description | StudyInstanceUID | SeriesInstanceUID | 인스턴스 수 |
|------------|--------------|------|----------|-----------|------------|-------------------|------------------|-------------------|------------:|
| `PAT001` | `DOE^JOHN` | `M` | `CT` | `ACC001` | `20240115` | `CT Abdomen` | `<OID_ROOT>.1.1` | `<OID_ROOT>.1.1.1` (`Axial 5mm`) | `5` |
| `PAT002` | `SMITH^JANE` | `F` | `MR` | `ACC002` | `20240220` | `MR Brain` | `<OID_ROOT>.2.1` | `<OID_ROOT>.2.1.1` (`T1 Axial`, 3) + `<OID_ROOT>.2.1.2` (`T2 Axial`, 3) | `6` |
| `PAT003` | `WANG^LEI` | `M` | `CR` | `ACC003` | `20240310` | `Chest PA` | `<OID_ROOT>.3.1` | `<OID_ROOT>.3.1.1` (`Chest`) | `2` |

- **SOP Instance UID 규칙**: `<SeriesInstanceUID>.<instance_number>` (1부터 시작)
- **전체 스터디 포함 날짜 범위**: `20240101-20240331`
- **음성(미존재) 테스트용 상수**: `PatientID=NONEXISTENT`,
  `StudyInstanceUID=1.2.3.999.999.999`, `Modality=US`
- **매칭 MWL Scheduled Procedure Step (`mwl-server`, `DCMTK_WLM`)**:
  - `ScheduledStationAETitle` (`0040,0001`): `MODALITY01` (`WLM_STATION_AE`로 변경 가능)
  - `ScheduledStationName` (`0040,0010`): `STATION01`
  - `ScheduledPerformingPhysicianName` (`0040,0006`): `PHYSICIAN^A`
  - `ScheduledProcedureStepStartTime` (`0040,0003`): `120000`
  - `ScheduledProcedureStepStartDate` (`0040,0002`): `20240115`(CT), `20240220`(MR), `20240310`(CR)

### 합성 PixelData 활성화 및 `OID_ROOT` 격리

기본값(`GENERATE_PIXEL_DATA=false`)은 빠른 기동을 위해 헤더 전용 픽스처를
생성합니다. 영상 렌더링·디코딩·PixelData 무결성(SHA-256)을 검증하려면 `.env`에
아래 설정을 추가하세요:

```bash
# 경량 해상도 (CT 128x128, MR 128x128, CR 224x224)
GENERATE_PIXEL_DATA=true
PIXEL_DATA_PROFILE=conservative

# 또는 실무형 진단 해상도 (CT 512x512, MR 256x256, CR 1024x1024)
PIXEL_DATA_PROFILE=realistic

# 선택: 모든 Study/Series/SOP UID를 사용자 지정 루트로 격리
OID_ROOT=1.2.826.0.1.3680043.8.499.9001
```

변경 후 `docker compose up -d --wait`를 실행하면 `pacs-server`가
`/dicom/db/DCMTK_PACS/.indexed`의 시그니처 변경을 감지해 정상 외부 스터디는
유지한 채 `seed/`만 자동으로 재생성·재색인합니다.

---

## 4. 역할별 SUT 연동 테스트 플레이북

### 4.1 의료 영상 뷰어 / 워크스테이션 SUT (예: `dicom_viewer`)

`127.0.0.1:11112`(`DCMTK_PACS`)에 접속하는 뷰어의 표준 검증 흐름:

1. **연결 확인 (`C-ECHO`)**: `DCMTK_PACS`(`127.0.0.1:11112`)와의 어소시에이션
   및 프레젠테이션 컨텍스트 협상 확인.
2. **스터디·시리즈 조회 (`C-FIND`)**:
   - `QueryRetrieveLevel=STUDY`로 `PatientName="DOE*"` 또는
     `StudyDate="20240101-20240331"`을 질의하여 `PAT001`(1건) 또는
     전체 3건(`PAT001`–`PAT003`) 반환을 검증합니다.
   - `QueryRetrieveLevel=SERIES`로 `StudyInstanceUID="1.2.826.0.1.3680043.8.499.2.1"`을
     질의하여 2개 시리즈(`T1 Axial`, `T2 Axial`)를 확인합니다.
   - **DCMTK 동작 주의**: `dcmqrscp`는 `STUDY` 레벨에서 `ModalitiesInStudy`
     필터를 적용하지 않습니다. 모달리티 필터링은 반드시 `SERIES` 레벨의
     `Modality`(`0008,0060`) 태그로 검증하거나 뷰어 측 클라이언트 폴백 로직을
     검증하세요.
3. **영상 수신 (`C-GET` 또는 `C-MOVE`)**:
   - **`C-GET` 방식**: `1.2.826.0.1.3680043.8.499.1.1`을 동일 어소시에이션으로
     직접 수신하여 CT 5장, `SOPInstanceUID` 일치, `GENERATE_PIXEL_DATA=true` 시
     픽셀 데이터 유효성을 검증합니다.
   - **`C-MOVE` 방식**: 2.3절에 따라 뷰어 로컬 수신기를 등록하고 `-aem <VIEWER_AE>`로
     요청하여 `NumberOfCompletedSuboperations=5`, `NumberOfFailedSuboperations=0`과
     실제 수신 파일 도착을 확인합니다.
4. **다국어 문자셋 및 복합 IOD 검증**:
   - `SpecificCharacterSet=ISO_IR 192`(UTF-8, 예: 한글 환자명)를 포함한 DICOM
     객체를 `C-STORE` 후 `C-FIND`로 재조회해 문자열 왕복 무결성을 확인합니다.
   - 패치된 `dcmqrscp`는 `-DDCMTK_WITH_ICU=OFF`로 빌드되어 ISO 2022 이스케이프
     시퀀스(`ISO 2022 IR 149`/`87`) 변환 매칭을 수행하지 않으므로, 비ASCII
     테스트는 `ISO_IR 192`(UTF-8)를 사용하세요.

### 4.2 모달리티 / 획득 장비 / HL7-FHIR 게이트웨이 SUT (예: `pacs_bridge`)

`mwl-server`(`127.0.0.1:11115`, `DCMTK_WLM`)와 `pacs-server`(`127.0.0.1:11112`,
`DCMTK_PACS`)를 함께 사용하는 워크플로:

1. **예약 워크리스트 조회 (`MWL C-FIND -W`)**:
   ```bash
   # 호스트에서 실행 (로컬 DCMTK 설치 시) — 2024년 1~2월 CT 예약 건 조회
   findscu -v -W -aet MODALITY01 -aec DCMTK_WLM 127.0.0.1 11115 \
       -k "0010,0010" \
       -k "0010,0020" \
       -k "0008,0050" \
       -k "0020,000d" \
       -k "0040,0100[0].0008,0060=CT" \
       -k "0040,0100[0].0040,0001=MODALITY01" \
       -k "0040,0100[0].0040,0002=20240101-20240228"
   ```
   `PAT001`(`DOE^JOHN`, `ACC001`, `CT`)은 포함되고 `PAT003`(`CR`, `20240310`)은
   제외되는지 검증합니다.
2. **DICOM 태그 매핑**: 조회한 `PatientID`, `PatientName`, `AccessionNumber`,
   `StudyInstanceUID`를 SUT가 생성하는 영상 인스턴스(신규 `SeriesInstanceUID`,
   `SOPInstanceUID`)에 매핑합니다.
3. **`C-STORE` 전송**: 생성한 인스턴스를 `127.0.0.1:11112`(`DCMTK_PACS`) 또는
   빈 아카이브인 `127.0.0.1:11113`(`DCMTK_PAC2`)으로 저장합니다.
4. **저장 확인 (`C-FIND`)**: `DCMTK_PAC2`(`127.0.0.1:11113`)에 `AccessionNumber`와
   `StudyInstanceUID`로 조회하여 기대한 인스턴스 수와 UID가 정확히 색인되었는지
   검증합니다.

### 4.3 자체 PACS 서버 / 라우터 / 다중 PACS 연동 SUT (예: `pacs_system`)

자체 PACS 서버나 라우터를 검증할 때는 **두 가지 방향**을 모두 활용할 수 있습니다.

#### 방향 1 — SUT가 `dcmtk-docker` 피어들과 라우팅·페더레이션 수행

- 사전 적재된 `DCMTK_PACS`(`11112`)를 업스트림 아카이브로, 빈
  `DCMTK_PAC2`(`11113`)를 보조 PACS 피어로, `STORE_SCP`(`11114`)를 경량
  다운스트림 수신기로 배치합니다.
- 라우터가 `STORE_SCP`(`127.0.0.1:11114`)로 영상을 전달한 뒤 수신 볼륨을 직접
  검증합니다:
  ```bash
  docker compose exec -T storescp-receiver ls -1 /dicom/received/
  ```

#### 방향 2 — `dcmtk-docker` 내장 테스트 스위트로 외부 자체 PACS 검증

`scripts/fixture-manifest.sh`와 `tests/test-*.sh`는 `PACS_HOST`, `PACS_PORT`,
`PACS_AE_TITLE`, `OID_ROOT` 환경 변수를 지원하므로, `test-client`를 외부
PACS(`pacs_system`, Orthanc, dcm4chee 등) 대상 자동 호환성 검증 드라이버로
사용할 수 있습니다.

> **참고:** `./pacs.sh test`는 `LOAD_SMOKE_*` 변수만 컨테이너로 전달합니다.
> 외부 PACS를 대상으로 실행할 때는 `docker compose exec -T -e ...`로 직접
> 환경 변수를 넘기세요.

```bash
# 예시: 외부 PACS가 dicom-net에서 "my-pacs:11112" (AE: MY_PACS)로 실행 중인 경우
# (또는 macOS/Windows 및 host-gateway 적용 Linux에서 host.docker.internal:4242 지정)

# 1. 합성 픽스처 디렉터리를 외부 PACS에 적재
#    (dicom-templates/*.dump 비-DICOM 파일을 피하기 위해 ct/mr/cr 명시)
docker compose exec -T test-client \
    storescu -v -aet TEST_SCU -aec MY_PACS \
    +sd +r my-pacs 11112 \
    /dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr

# 2. 외부 MY_PACS 대상으로 C-ECHO, C-FIND, C-GET, 프로토콜 커버리지 실행
docker compose exec -T \
    -e PACS_HOST=my-pacs \
    -e PACS_PORT=11112 \
    -e PACS_AE_TITLE=MY_PACS \
    test-client bash -c '
        /tests/test-echo.sh &&
        /tests/test-find.sh &&
        /tests/test-get.sh &&
        /tests/test-protocol-coverage.sh
    '
```

외부 PACS의 기존 스터디와 UID가 충돌하지 않도록 `.env`에 고유한 `OID_ROOT`를
지정해 `test-client`를 시작하면 생성 파일과 모든 테스트 검증식이 해당 루트를
자동으로 따릅니다.

---

## 5. 무손실 압축, 보안 오버레이 및 경계·오류 테스트

### 5.1 무손실 압축 Transfer Syntax 연동

`.env` 또는 실행 환경 변수에서 `DICOM_TRANSFER_SYNTAX`(압축 `C-MOVE`까지
검증할 경우 `DICOM_MOVE_TRANSFER_SYNTAX`도 동일 값으로 지정)를 전환하여 SUT의
코덱 협상 능력을 검증합니다:

| 프리셋 | Transfer Syntax UID | 설명 |
|--------|---------------------|------|
| `uncompressed` *(기본값)* | Implicit/Explicit VR LE, Explicit VR BE | 기본 비압축 상호운용성 |
| `jpeg-lossless` | `1.2.840.10008.1.2.4.70` | JPEG Lossless Process 14 SV1 |
| `jpeg-ls-lossless` | `1.2.840.10008.1.2.4.80` | JPEG-LS Lossless |
| `rle-lossless` | `1.2.840.10008.1.2.5` | RLE Lossless |
| `deflated` | `1.2.840.10008.1.2.1.99` | Deflated Explicit VR Little Endian |

```bash
DICOM_TRANSFER_SYNTAX=jpeg-ls-lossless \
DICOM_MOVE_TRANSFER_SYNTAX=jpeg-ls-lossless \
GENERATE_PIXEL_DATA=true \
docker compose up -d --wait
```

**경계 조건**: DCMTK `3.6.9`의 `dcmqrscp`는 `C-MOVE` 시 압축된 PixelData를
비압축으로 실시간 트랜스코딩하지 않습니다. 압축 저장된 스터디를 `C-MOVE`로
전달하려면 `DICOM_MOVE_TRANSFER_SYNTAX`를 저장 인코딩과 일치시키거나,
`C-GET`에서 해당 Transfer Syntax 프레젠테이션 컨텍스트를 제안하세요.

### 5.2 외부 클라이언트의 상호 TLS(mTLS) 연동 (`docker-compose.tls.yml`)

`docker-compose.tls.yml` 오버레이를 적용하면 `pacs-server`(`11112`),
`pacs-server-2`(`11113`), `storescp-receiver`(`11114`)가 엄격한 상호 TLS
(`+tls` / `+cf` / `-rc`)를 강제합니다. 임시 CA가 X.509 v3 서버·클라이언트
인증서를 서명한 직후 `ca-key.pem`을 즉시 삭제하며, `test-client`에는
클라이언트 번들(`tls-client-certs`)만 **`/dicom/certs`** 경로에 읽기 전용으로
마운트됩니다.

#### 호스트 외부 SUT용 클라이언트 인증서 추출 절차

```bash
# 1. mTLS 오버레이 기동
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --wait

# 2. ca-cert.pem, client-cert.pem, client-key.pem을 호스트로 복사
mkdir -p ./tmp-tls-client
docker compose -f docker-compose.yml -f docker-compose.tls.yml \
    cp test-client:/dicom/certs/. ./tmp-tls-client/
chmod 0600 ./tmp-tls-client/client-key.pem

# 3. 호스트에서 상호 TLS + 피어/호스트명 검증으로 C-ECHO 확인
echoscu -v \
    +tls ./tmp-tls-client/client-key.pem ./tmp-tls-client/client-cert.pem \
    +cf ./tmp-tls-client/ca-cert.pem -rc \
    -aet MY_TLS_SUT -aec DCMTK_PACS localhost 11112
```

- **기본 서버 SAN**: 생성된 서버 인증서에는 `DNS:pacs-server`,
  `DNS:pacs-server-2`, `DNS:storescp-receiver`, `DNS:localhost`,
  `IP:127.0.0.1`이 포함되어 있어 `localhost`·`127.0.0.1` 접속 시 별도 설정
  없이 SAN 검증을 통과합니다.
- **사용자 지정 호스트명/LAN IP**: TLS 기동 전 `TLS_SERVER_SAN`을 설정하세요
  (예: `TLS_SERVER_SAN="DNS:pacs.test.local,IP:10.0.0.50"`). 값이 바뀌면
  `.san.sig` 감지를 통해 인증서가 원자적으로 자동 갱신됩니다.
- **권장 음성 TLS 테스트 시나리오**:
  1. **평문 차단 검증**: 암호화 없이 `127.0.0.1:11112`로 `C-ECHO` 전송 → 핸드셰이크
     실패 확인.
  2. **클라이언트 인증서 미제출 차단**: 서버 인증서만 검증하고 클라이언트 키쌍을
     생략 → `-rc` 강제에 따른 거부 확인.
  3. **신뢰되지 않은 CA 클라이언트 인증서 차단**: 자체 서명된 임의 CA의 클라이언트
     인증서 제출 → 거부 확인.
- **TLS 적용 범위 한계**: DCMTK `3.6.9` 제약으로 `mwl-server`(`wlmscpfs`,
  `11115`)와 송신 `C-MOVE` 서브 어소시에이션은 평문으로 동작합니다. 종단간
  암호화 영상 수신 검증에는 **`C-GET`**을 사용하세요.
- **정리**: 테스트 완료 후 임시 개인 키가 저장소에 남지 않도록
  `rm -rf ./tmp-tls-client/`로 삭제하세요.

### 5.3 제한 AE 화이트리스트 모드 연동 (`docker-compose.restricted.yml`)

`docker-compose.restricted.yml`을 적용하면 `pacs-server`와 `pacs-server-2`의
`AETable` `Peers`가 `ANY`에서 `all_peers`로 전환됩니다.

**중요한 DCMTK 동작 특성**: 제한 모드에서 `dcmqrscp`는 `Calling AE Title`뿐만
아니라 클라이언트 소스 IP의 **역방향 DNS(PTR) 조회 결과**가 `HostTable`의
호스트명과 일치하는지 함께 검증합니다.

- 호스트에서 접속한 트래픽은 Docker 브리지 게이트웨이 IP(예: `172.18.0.1`)로
  NAT되어 PTR이 일치하지 않으므로, **제한 모드 접근 제어 테스트는 토폴로지 B
  (`dicom-net`에 합류한 컨테이너 SUT)**로 수행해야 합니다:

```bash
# 1. "sut-client" 컨테이너(AE: SUT_ALLOWED)의 인바운드 연결을 허용하여 제한 모드 기동
EXTRA_PEERS="sut_allowed=SUT_ALLOWED:sut-client:11112" \
EXTRA_PEERS_ALLOW_INBOUND=true \
docker compose -f docker-compose.yml -f docker-compose.restricted.yml up -d --wait

# 2. 양성 테스트: 호스트명 "sut-client" + Calling AE "SUT_ALLOWED" 허용 확인
docker run --rm --network dcmtk-docker_dicom-net --name sut-client --hostname sut-client \
    my-sut-image:test --host pacs-server --port 11112 --aet SUT_ALLOWED --aec DCMTK_PACS

# 3. 음성 테스트: 미등록 Calling AE "ROGUE_AE" 거부(BadAEService / Association Rejected) 확인
docker run --rm --network dcmtk-docker_dicom-net --name sut-client --hostname sut-client \
    my-sut-image:test --host pacs-server --port 11112 --aet ROGUE_AE --aec DCMTK_PACS
```

`docker-compose.restricted.yml`과 `docker-compose.tls.yml`은 **어느 `-f`
순서로 조합해도** 동일하게 동작하므로 mTLS와 AE 화이트리스트를 동시에 검증할
수 있습니다.

### 5.4 쿼터, PDU 분할 및 동시성 경계 테스트

`.env`에서 아래 설정을 조정한 뒤 `docker compose up -d --wait`로 재적용하여
SUT의 오류 복구 및 한계 처리 능력을 검증할 수 있습니다:

| 변수 | 기본값 | 연동 테스트 목적 |
|------|--------|------------------|
| `MAX_PDU_SIZE` | `16384` | `4096`으로 낮춰 SUT의 P-DATA-TF PDU 분할·재조립 정상 동작 검증 |
| `MAX_ASSOCIATIONS` | `16` | 동시 요청 시 SUT 연결 풀링·재시도·백오프 동작 검증 |
| `MAX_STUDIES` | `200` | 낮은 값(예: `2`)으로 설정해 스터디 수 초과 시 FIFO 축출 동작 검증 |
| `MAX_BYTES_PER_STUDY` | `1024mb` | 낮은 값(예: `16kb`)으로 설정해 `0xA700` `OutOfResources` C-STORE 거부 처리 검증 |

---

## 6. 테스트 케이스 간 결정론적 상태 격리

테스트 케이스의 전제 조건에 맞춰 가장 가벼운 초기화 단계를 선택하세요:

| 목적 | 실행 명령 | 소요 시간 | 초기화 후 상태 |
|------|-----------|-----------|----------------|
| `C-MOVE` 수신기(`/dicom/received`)만 비우기 | `docker compose exec -T test-client sh -c 'rm -rf /dicom/received/*'` | `1초 미만` | `pacs-server` 유지, `/dicom/received` 비움 |
| 양쪽 PACS 아카이브를 **완전히 비우기** (재시딩 방지) | 아래 빈 아카이브 초기화 스니펫 실행 | `약 3초` | `DCMTK_PACS`·`DCMTK_PAC2` 비움 (0바이트 `.indexed` 마커 유지) |
| 전체 4개 볼륨 초기화 및 시드 재적재 | `./pacs.sh reset` | `약 10~20초` | `DCMTK_PACS` 13건 재시딩, `DCMTK_PAC2`·`STORE_SCP` 비움, `DCMTK_WLM` 재생성 |
| 호스트 측 생성 픽스처(`./data/{ct,mr,cr}`) 정리 | `./pacs.sh clean-data` | `1초 미만` | `data/dicom-templates/` 보존 |

### 빠른 빈 아카이브 초기화 스니펫 (재시딩 없이 비우기)

```bash
for svc in pacs-server pacs-server-2; do
    docker compose exec -T "${svc}" sh -c '
        find /dicom/db -mindepth 1 -delete 2>/dev/null || true
        mkdir -p "/dicom/db/${AE_TITLE}"
        touch "/dicom/db/${AE_TITLE}/.indexed"
    '
done
docker compose restart pacs-server pacs-server-2
docker compose up -d --wait
```

`touch`로 생성된 **0바이트** `.indexed` 마커가 있으면 `scripts/entrypoint.sh`가
의도적인 빈 아카이브 상태로 인식하여 `PAT001`–`PAT003`을 다시 적재하지 않고
깨끗한 빈 `index.dat`로 `dcmqrscp`를 재기동합니다.

---

## 7. 자동화 CI/CD 파이프라인 통합

### 패턴 A — 사전 빌드된 GHCR 이미지를 활용한 GitHub Actions (최속 기동)

다운스트림 CI 실행마다 C++17 패치 `dcmqrscp`를 소스에서 다시 빌드(~3~4분)하는
대신, 릴리스 태그(`ref: v0.8.1`)로 저장소를 체크아웃하고 서명된 멀티아키텍처
(`amd64`/`arm64`) GHCR 이미지 `ghcr.io/kcenon/dcmtk-docker:v0.8.1`로 오버라이드하면
수십 초 내에 PACS 피어를 기동할 수 있습니다.

> **공급망 권장사항:** 외부 워크플로에서는 `actions/checkout`,
> `actions/upload-artifact`를 전체 40자 커밋 SHA로 고정하고, `dcmtk-docker`는
> 태그된 릴리스(`ref: v0.8.1`) 또는 불변 GHCR 다이제스트
> (`ghcr.io/kcenon/dcmtk-docker:v0.8.1@sha256:...`)로 핀닝하세요.

```yaml
name: External PACS Integration Tests

on: [push, pull_request]

jobs:
  pacs-integration:
    runs-on: ubuntu-latest
    timeout-minutes: 20
    steps:
      - name: Checkout SUT repository
        uses: actions/checkout@<40-char-commit-sha>

      - name: Checkout dcmtk-docker test peer
        uses: actions/checkout@<40-char-commit-sha>
        with:
          repository: kcenon/dcmtk-docker
          ref: v0.8.1
          path: dcmtk-docker

      - name: Start prebuilt dcmtk-docker stack (skip C++ rebuild)
        working-directory: dcmtk-docker
        run: |
          cat > docker-compose.ghcr.yml <<'EOF'
          services:
            pacs-server:       { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            pacs-server-2:     { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            storescp-receiver: { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            mwl-server:        { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
            test-client:       { image: ghcr.io/kcenon/dcmtk-docker:v0.8.1 }
          EOF
          cp env.default .env
          HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
            docker compose -f docker-compose.yml -f docker-compose.ghcr.yml \
            up -d --no-build --wait --wait-timeout 120
          ./pacs.sh status

      - name: Run SUT PACS integration suite
        env:
          PACS_HOST: 127.0.0.1
          PACS_PORT: "11112"
          PACS_AE_TITLE: DCMTK_PACS
          PACS2_PORT: "11113"
          PACS2_AE_TITLE: DCMTK_PAC2
          STORESCP_PORT: "11114"
          STORESCP_AE_TITLE: STORE_SCP
          MWL_PORT: "11115"
          MWL_AE_TITLE: DCMTK_WLM
        run: |
          # 프로젝트의 통합 테스트 명령(ctest, pytest, mvn test 등)으로 대체
          ./scripts/run-pacs-integration-tests.sh

      - name: Collect PACS diagnostics on failure
        if: failure()
        working-directory: dcmtk-docker
        run: |
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml logs --no-color > pacs-logs.txt
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml exec -T pacs-server cat /tmp/dcmqrscp.cfg > dcmqrscp-primary.cfg || true

      - name: Upload PACS diagnostics on failure
        if: failure()
        uses: actions/upload-artifact@<40-char-commit-sha>
        with:
          name: pacs-integration-diagnostics
          path: |
            dcmtk-docker/pacs-logs.txt
            dcmtk-docker/dcmqrscp-primary.cfg

      - name: Tear down PACS stack
        if: always()
        working-directory: dcmtk-docker
        run: |
          docker compose -f docker-compose.yml -f docker-compose.ghcr.yml down -v --remove-orphans
```

### 패턴 B — 언어별 테스트 러너 픽스처 수명 주기 체크리스트

`CTest`, `pytest`, `JUnit`, `Go test` 기반 통합 테스트 작성 시 권장 규칙:

1. **세션 시작 게이트**: `127.0.0.1:11112`–`11115` 헬스 확인(`./pacs.sh status`
   또는 `C-ECHO` 프로브)을 선행하고 미기동 시 명확한 안내 메시지로 즉시 실패 처리.
2. **케이스별 UID 격리**: `C-STORE` 쓰기 테스트는 케이스마다 고유한
   `StudyInstanceUID`/`SOPInstanceUID` 접미사를 부여하거나 초기 빈 상태인
   `DCMTK_PAC2`(`11113`)를 대상으로 수행해 `PAT001`–`PAT003` 검증과 간섭 방지.
3. **실패 진단 아티팩트 수집**: 실패 시 `docker compose logs pacs-server`와
   `/tmp/dcmqrscp.cfg`를 함께 저장해 DIMSE 상태 코드, 협상된 Transfer Syntax,
   `HostTable` 구성을 즉시 추적 가능하게 유지.

---

## 8. 외부 연동 문제 해결 매트릭스

| 증상 | 주요 원인 | 진단 및 해결 방법 |
|------|-----------|-------------------|
| Linux에서 `host.docker.internal` 대상 `C-MOVE` 실패 | Linux Docker Engine은 `extra_hosts` 없이 `host.docker.internal`을 해석하지 않거나, 호스트 수신기가 `127.0.0.1`에만 바인딩됨 | `extra_hosts: ["host.docker.internal:host-gateway"]` 오버라이드 추가 및 호스트 수신기 `0.0.0.0` 바인딩(2.3절), 또는 `dicom-net` 합류(토폴로지 B)·`C-GET` 사용 |
| 호스트에서 `docker-compose.restricted.yml` 접속 시 `Association Rejected` (`BadAEService`) | 호스트 트래픽이 Docker 브리지 게이트웨이 IP로 NAT되어 역방향 DNS(PTR)가 `HostTable` 호스트명과 불일치 | SUT 컨테이너를 `dicom-net`에 `--hostname` 고정 후 `EXTRA_PEERS` + `EXTRA_PEERS_ALLOW_INBOUND=true`로 실행(5.3절) |
| 압축 스터디 `C-MOVE` 시 `0xC000` 또는 서브 오퍼레이션 실패 | `dcmqrscp`는 실시간 트랜스코딩을 지원하지 않으며 `DICOM_MOVE_TRANSFER_SYNTAX`가 저장 인코딩과 불일치 | `DICOM_MOVE_TRANSFER_SYNTAX`를 `DICOM_TRANSFER_SYNTAX`와 동일하게 설정(5.1절)하거나 일치 컨텍스트로 `C-GET` 사용 |
| `ModalitiesInStudy=CT`로 `C-FIND` 시 3개 스터디 모두 반환 | `dcmqrscp`가 `STUDY` 레벨 `ModalitiesInStudy` 필터를 무시함 | `QueryRetrieveLevel=SERIES`에서 `Modality`(`0008,0060`) 태그로 필터링(4.1절) |
| 호스트 mTLS 클라이언트에서 인증서 SAN 검증 실패 | 기본 서버 SAN(`localhost`, `127.0.0.1`, 서비스명)에 없는 LAN IP·커스텀 호스트명으로 접속 | `localhost`/`127.0.0.1`로 접속하거나 `docker-compose.tls.yml` 기동 전 `TLS_SERVER_SAN` 지정(5.2절) |
| `./pacs.sh test store` 또는 `./pacs.sh test all` 실행 후 `C-FIND` 0건 | 해당 스위트가 `/dicom/db`를 비우고 0바이트 `.indexed` 마커를 기록함 | `./pacs.sh reset`으로 사전 적재 13건 복원(6절) |
| `storescu +sd +r ... /dicom/testdata` 실행 중 중단 | `/dicom/testdata/dicom-templates/*.dump`에 비-DICOM 텍스트 템플릿이 포함됨 | 항상 `/dicom/testdata/ct /dicom/testdata/mr /dicom/testdata/cr`을 명시적으로 전달 |
| `dicom-net` 내부 컨테이너에서 `11113`/`11114`/`11115` 연결 거부 | 내부 `DICOM_PORT`(`11112`) 대신 호스트 매핑 포트로 접속 | `dicom-net` 내부에서는 항상 `<서비스명>:11112`로 접속(1절·2.2절) |

세부 참고 문서는 [05_usage_guide.kr.md](05_usage_guide.kr.md),
[07_dicom_operations.md](07_dicom_operations.md),
[08_test_suite.md](08_test_suite.md),
[09_configuration.md](09_configuration.md),
[10_security.md](10_security.md),
[11_troubleshooting.md](11_troubleshooting.md),
[ECOSYSTEM.md](ECOSYSTEM.md)를 참조하세요.
