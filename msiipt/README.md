# msiipt/grafana 빌드 자료

`docker.io/msiipt/grafana:13.4.0-fix`를 다시 만들고 검증하는 데 필요한 것을 모아 둔 폴더입니다. Grafana Labs 공식 이미지가 아닙니다.

이미지 구성:

- **취약점 조치:** Grafana OSS 13.4.0을 Go 1.27.5와 golang.org/x/net v0.64.0으로 다시 빌드했습니다(CVE-2026-97044).
- **번들 플러그인 19개:** 7개는 백엔드를 패치된 의존성으로 다시 빌드했고, 12개는 공식 서명본입니다.
- **내부망 전용 설정:** 인터넷에 연결하는 기능을 모두 끈 설정이 이미지에 들어 있습니다(Dockerfile의 `final-distroless` 단계 ENV). compose에는 `environment:`가 필요 없습니다.
- **빌드 PC 정보 없음:** Go 바이너리는 `-trimpath`로 빌드해 빌드한 PC의 경로(사용자 이름 포함)가 들어가지 않습니다. 빌드 PC의 사용자 번호(macOS 501)가 소유자인 파일도 없습니다.
- **검사 기준:** Trivy CRITICAL·HIGH·secret이 모두 0이고, 빌드한 PC의 홈 경로·호스트 이름·임시 경로가 이미지에 없어야 합니다.

## 이력

| 태그 | 상태 | 내용 |
| --- | --- | --- |
| `13.4.0-p1` | 폐기, 배포·push 안 함 | 다시 빌드한 플러그인 바이너리 7개에 빌드 PC의 홈 경로(사용자 이름)가 들어 있었습니다(`-trimpath` 누락). 파일 5,462개의 소유자도 macOS 사용자 번호(501)였습니다. |
| `13.4.0-fix` | 현재, Docker Hub에 올림 | 빌드할 때 이름은 `13.4.0-p2`였습니다. p1과 같은 소스·버전입니다. 플러그인 7개를 `-trimpath`로 다시 빌드하고, 501이던 파일 소유자를 root로 바꿨습니다. 반출 단계에 빌드 PC 정보 검사를 추가했습니다. |

## 구성

| 경로 | 내용 |
| --- | --- |
| `plugins.tsv` | 번들 플러그인 19개의 고정 버전. `rebuild_repo`가 있는 7개는 해당 커밋에서 백엔드를 다시 빌드 |
| `build/build.sh` | 백엔드 → 프론트엔드 → 플러그인 → tarball → 이미지 → 반출 파일 순서로 빌드 |
| `build/plugins.sh` | `data/plugins-bundled` 재구성(공식 패키지 다운로드 + 7개 백엔드 재빌드·교체) |
| `build/patches/` | 재빌드하는 플러그인 저장소별 패치(go.mod/go.sum, Redis는 SDK API 수정 포함) |
| `test/` | 검증 스크립트(아래 표) |
| `deploy/docker-compose.yml` | 서버용 compose. 업그레이드·롤백 절차가 주석에 있음 |

소스 변경(브랜치 `fix/13.4.0-x-net-cve-2026-97044`):

- go.mod·go.sum 76개: x/net v0.64.0, x/crypto v0.60.0
- `go.work`의 `toolchain go1.27.5`
- `Makefile`의 `GO_VERSION`
- `Dockerfile`: Go 빌더 이미지, distroless 단계의 내부망 설정과 라벨, tgz-builder 단계의 `--no-same-owner`(macOS에서 만든 tarball의 소유자를 이미지에 넣지 않음)

## 빌드

필요한 것: podman, Go(go.work의 toolchain 지시어로 1.27.5 자동 설치), git, curl, jq, unzip, openssl, trivy. 플러그인과 Go 모듈을 받아야 하므로 인터넷이 되는 PC에서 실행합니다.

```bash
msiipt/build/build.sh                     # 전체
msiipt/build/build.sh plugins targz image # 일부만
```

결과물은 `dist/msiipt-grafana-<버전>-<패치>/`에 생깁니다: 이미지 파일(`.tar.gz`), `.sha256`, `docker-compose.yml`. 반출(`export`) 단계는 두 가지를 검사하고, 하나라도 걸리면 실패합니다.

- 빌드 PC의 홈 경로·호스트 이름·임시 경로가 이미지에 있는지
- Trivy CRITICAL·HIGH·secret이 0인지

Trivy DB는 약 150 MiB입니다. 이 네트워크에서는 HTTP/2로 받으면 100 MiB 지점에서 끊기고, 기본 5분 제한으로는 시간이 부족합니다. 그래서 `build.sh`는 HTTP/1.1과 15분 제한으로 받습니다. 직접 받을 때는 아래 명령을 씁니다.

```bash
GODEBUG=http2client=0 trivy image --download-db-only --timeout 45m
```

같은 버전을 다시 고쳐 빌드하는 순서(예: `13.4.0-fix2`):

1. 의존성 수정
2. 해당 단계 재빌드
3. 아래 테스트 실행
4. `PATCH=fix2 msiipt/build/build.sh image export`
5. `deploy/docker-compose.yml`의 image 줄을 `13.4.0-fix2`로 변경

태그 이름은 `<버전>-fix`입니다(다음 Grafana 버전이면 `13.4.1-fix`). Docker Hub에 올린 태그는 다른 빌드로 덮어쓰지 않습니다. 같은 버전을 다시 빌드하면 `-fix2`처럼 새 이름을 붙입니다.

플러그인 추가·제거:

1. `plugins.tsv` 수정 후 `build/plugins.sh` 실행
2. 다시 빌드해 서명이 없어진 플러그인은 Dockerfile의 `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS`에 추가
3. 새 플러그인은 `trivy rootfs data/plugins-bundled`로 검사하고, 외부 URL을 호출하는지 확인

## 테스트

먼저 도구 이미지를 만듭니다. 로그와 작업 파일은 `$TMPDIR/msiipt-work/test`에 생기며, `WORK=`로 바꿀 수 있습니다.

```bash
podman build --platform linux/arm64 --pull=always -t localhost/e2e-tools:latest msiipt/test/tools
```

도구 이미지와 Redis, PostgreSQL 같은 보조 이미지는 Mac 아키텍처(arm64)로 받습니다. 받을 때 `--platform`을 붙이지 않습니다. amd64 에뮬레이션에서는 문제가 생깁니다.

- `redis:7-alpine`이 멈춥니다.
- tcpdump 캡처가 동작하지 않습니다.

amd64로 받는 것은 검사 대상 이미지와 `grafana/grafana:12.2.9` 둘입니다. `e2e-compose.sh`는 서버와 같게 `DOCKER_DEFAULT_PLATFORM=linux/amd64`로 실행하므로 12.2.9가 arm64이면 "no such image"로 실패합니다. 다른 스크립트는 12.2.9의 아키텍처와 상관없이 동작합니다.

```bash
podman pull --platform linux/amd64 docker.io/grafana/grafana:12.2.9
```

| 스크립트 | 확인 내용 | 13.4.0-fix 결과 |
| --- | --- | --- |
| `test/e2e-airgap.sh <이미지>` | 인터넷이 없는 네트워크에서 기동해 외부로 나가는 DNS·패킷을 감시, 플러그인 19개 로드·서명, 데이터소스 백엔드, 설정·CSP·메뉴 | 50/50, 외부 패킷 0 |
| `test/e2e-compose.sh` | 서버와 같은 방식(`podman compose`): 12.2.9 compose → 백업 → 새 compose로 업그레이드 → 데이터 확인 → 브라우저 CSP 확인 → 롤백 | 32/33 (아래 참고) |
| `test/e2e-postgres.sh [이미지]` | 실제 PostgreSQL 17로 12.2.9 → 13.4.0-fix: 12.2.9가 저장한 비밀번호로 연결, 쿼리, 알림 | 12/12 |
| `test/plugin-diff.sh [이전] [새]` | 두 이미지가 오프라인에서 로드하는 플러그인 비교(업그레이드 시 사라지는 플러그인 확인) | — |

`e2e-compose.sh`의 실패 1건은 Flow 패널이 설정 전 기본 예제를 GitHub에서 받으려다 CSP에 막힌 것입니다. 의도된 동작입니다.

## 알아둘 점

- **Grafana 13에서 빠진 데이터소스:** loki, mssql, tempo, jaeger, zipkin, opentsdb, cloudwatch, azure-monitor, stackdriver, pyroscope, parca는 13부터 기본 내장이 아닙니다. 시작할 때 grafana.com에서 받는 방식이라 이 이미지에는 없습니다. 필요하면 `plugins.tsv`에 추가해야 합니다.
- **브라우저 차단(CSP):** 외부 호스트가 없어서 Geomap 배경지도와 외부 URL 이미지가 막힙니다. Flow 패널은 SVG·YAML을 패널에 직접 붙여 넣어 씁니다. 내부 서버를 허용하려면 `GF_SECURITY_CONTENT_SECURITY_POLICY_TEMPLATE`을 덮어써서 img-src·connect-src에 추가합니다.
- **카탈로그 오류 로그:** 관리 > 플러그인 화면을 열면 로그에 `/api/gnet/plugins ... 502`가 찍힙니다. grafana.com 카탈로그를 막아 둔 결과입니다.
- **셸 없음(distroless):** `podman exec -it grafana sh`는 안 됩니다. `podman exec grafana grafana cli admin reset-admin-password '<새 비밀번호>'`처럼 grafana 바이너리를 직접 실행합니다.
- **플러그인 우선순위:** 볼륨의 `plugins/`에 넣은 플러그인도 로드되며, 같은 ID의 번들 플러그인보다 먼저 쓰입니다.
- **백업:** SQLite WAL 모드가 켜져 있으니 백업은 컨테이너를 내린 뒤에 합니다.
