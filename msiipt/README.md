# msiipt/grafana 빌드 자료

`docker.io/msiipt/grafana:13.4.1-fix`를 다시 만들고 검증하는 데 필요한 것을 모아 둔 폴더입니다. Grafana Labs 공식 이미지가 아닙니다. 이미지를 쓰는 방법은 [deploy/GUIDE.md](deploy/GUIDE.md)에 있습니다.

이미지 구성:

- **취약점 조치:** Grafana OSS 13.4.1 공식 소스로 빌드했습니다. Go 1.27.5와 golang.org/x/net v0.65.0이 이미 들어 있어 의존성을 따로 올리지 않습니다. 13.4.0에 있던 Grafana 자체 취약점 7건도 수정된 버전입니다(이력 참고).
- **번들 플러그인 23개:** 7개는 백엔드를 패치된 의존성으로 다시 빌드했고, 16개는 공식 서명본입니다. 버전은 모두 2026-12-24 기준 grafana.com 카탈로그 최신입니다.
- **준비된 대시보드 4개:** 서버 모니터링, PostgreSQL 모니터링, Redis 모니터링, JSON 데이터 조회가 `기본 대시보드` 폴더에 들어 있습니다.
- **내부망 전용 설정:** 인터넷에 연결하는 기능을 모두 끈 설정이 이미지에 들어 있습니다(Dockerfile의 `final-distroless` 단계 ENV). compose에는 `environment:`가 필요 없습니다. Redis 대시보드를 쓸 때만 `REDIS_URL` 같은 접속 정보를 넣습니다.
- **빌드 PC 정보 없음:** Go 바이너리는 `-trimpath`로 빌드해 빌드한 PC의 경로(사용자 이름 포함)가 들어가지 않습니다. 빌드 PC의 사용자 번호(macOS 501)가 소유자인 파일도 없습니다.
- **검사 기준:** Trivy CRITICAL·HIGH·secret이 모두 0이고, 빌드한 PC의 홈 경로·호스트 이름·임시 경로가 이미지에 없어야 합니다. Trivy는 Grafana 자체 CVE를 잡지 못합니다(직접 빌드한 바이너리는 버전이 `(devel)`로 기록됨). 릴리스 노트의 Security 항목을 따로 확인해야 합니다.

## 이력

| 태그 | 상태 | 내용 |
| --- | --- | --- |
| `13.4.0-p1` | 폐기, 배포·push 안 함 | 다시 빌드한 플러그인 바이너리 7개에 빌드 PC의 홈 경로(사용자 이름)가 들어 있었습니다(`-trimpath` 누락). 파일 5,462개의 소유자도 macOS 사용자 번호(501)였습니다. |
| `13.4.0-fix` | `13.4.1-fix`로 교체 | 13.4.1에서 수정된 Grafana 자체 취약점이 남아 있습니다. 기본 설정에서 해당되는 것은 3건입니다: SQL Expressions 메모리 손상(CVE-2026-142621, critical), Explore 링크 XSS(CVE-2026-130389, high), 대시보드 이동 권한 상승(CVE-2026-130388, high). 빌드할 때 이름은 `13.4.0-p2`였습니다. p1과 같은 소스·버전입니다. 플러그인 7개를 `-trimpath`로 다시 빌드하고, 501이던 파일 소유자를 root로 바꿨습니다. 반출 단계에 빌드 PC 정보 검사를 추가했습니다. |
| `13.4.1-fix` | 현재 | 13.4.1 소스로 다시 빌드했습니다. 대시보드 4개를 넣었습니다. 플러그인은 6개를 더하고(Loki, Logs Drilldown, Polystat, D3 Gauge, Datatable, HTML graphics) 2개를 뺐습니다(MySQL, Business Calendar). 고친 문제는 두 가지입니다: Redis가 끊겨도 실시간 그래프가 마지막 값을 계속 보여 주던 것, Grafana Advisor의 보고서가 끝나지 않던 것. 내부망 설정은 `13.4.0-fix`와 같고, 브라우저 식별 라이브러리의 통계 전송만 더 껐습니다(아래 "소스 변경"). |

## 구성

| 경로 | 내용 |
| --- | --- |
| `plugins.tsv` | 번들 플러그인 23개의 고정 버전. `rebuild_repo`가 있는 7개는 해당 커밋에서 백엔드를 다시 빌드 |
| `provisioning/` | 이미지의 `/etc/grafana/provisioning`에 그대로 들어가는 파일. 대시보드 4개와 Redis 데이터 소스(접속 정보는 컨테이너의 `REDIS_*` 환경 변수에서 읽음) |
| `build/build.sh` | 백엔드 → 프론트엔드 → 플러그인 → tarball → 이미지 → 반출 파일 순서로 빌드 |
| `build/plugins.sh` | `data/plugins-bundled` 재구성(공식 패키지 다운로드 + 7개 백엔드 재빌드·교체) |
| `build/patches/` | 재빌드하는 플러그인 저장소별 패치(go.mod/go.sum. Redis는 SDK API 수정과, 끊긴 것이 실시간 그래프에 보이게 하는 수정 포함) |
| `build/dashboards/` | 대시보드 4개를 만드는 스크립트. `provisioning/dashboards/msiipt/`의 JSON은 여기서 나온 결과물 |
| `test/` | 검증 스크립트(아래 표) |
| `deploy/docker-compose.yml` | 서버용 compose. 업그레이드·롤백 절차가 주석에 있음 |
| `deploy/README.md` | 서버에서 업그레이드하기 전에 하는 볼륨 백업 절차. 반출 폴더에 함께 들어감 |
| `deploy/GUIDE.md` | 이미지 사용 안내: 대시보드, PostgreSQL 로그와 JSON, Mattermost 알림, 플러그인 23개의 용도. 반출 폴더에 함께 들어감 |

소스 변경(브랜치 `13.4.1-fix`, `v13.4.1` 태그 기준):

- **`Dockerfile`:** distroless 단계의 내부망 설정과 라벨, `provisioning/` 복사, tgz-builder 단계의 `--no-same-owner`(macOS에서 만든 tarball의 소유자를 이미지에 넣지 않음)입니다.
- **`apps/advisor/pkg/app/checkregistry`:** `check_for_plugin_updates=false`(이 이미지의 기본값)이면 Grafana Advisor가 grafana.com 카탈로그를 조회하지 않습니다. 원래 코드는 조회에 실패하면 상태를 남기지 않아서, 보고서가 "진행 중"에서 끝나지 않습니다.
- **`public/app/core/services/backend_srv.ts`:** 브라우저 식별 라이브러리(FingerprintJS)의 통계 전송을 껐습니다. 원래는 화면을 1,000번 여는 동안 한 번꼴로 제작사 서버에 보냅니다. 이전 이미지에서도 CSP에 막혀 실제로 나가지는 않았습니다.

## 빌드

필요한 것: podman, Go(go.work에 적힌 1.27.5가 자동 설치됨), git, curl, jq, unzip, openssl, trivy. 플러그인과 Go 모듈을 받아야 하므로 인터넷이 되는 PC에서 실행합니다.

```bash
msiipt/build/build.sh                     # 전체
msiipt/build/build.sh plugins targz image # 일부만
```

결과물은 `dist/msiipt-grafana-<버전>-<패치>/`에 생깁니다: 이미지 파일(`.tar.gz`), `.sha256`, `docker-compose.yml`, `README.md`(볼륨 백업 절차), `GUIDE.md`(사용 안내), `dashboards/`(대시보드 JSON 4개). 반출(`export`) 단계는 두 가지를 검사하고, 하나라도 걸리면 실패합니다.

- 빌드 PC의 홈 경로·호스트 이름·임시 경로가 이미지에 있는지
- Trivy CRITICAL·HIGH·secret이 0인지

Trivy DB는 약 150 MiB입니다. 이 네트워크에서는 HTTP/2로 받으면 100 MiB 지점에서 끊기고, 기본 5분 제한으로는 시간이 부족합니다. 그래서 `build.sh`는 HTTP/1.1과 15분 제한으로 받습니다. 직접 받을 때는 아래 명령을 씁니다.

```bash
GODEBUG=http2client=0 trivy image --download-db-only --timeout 45m
```

같은 버전을 다시 고쳐 빌드하는 순서(예: `13.4.1-fix2`):

1. 의존성 수정
2. 해당 단계 재빌드
3. 아래 테스트 실행
4. `PATCH=fix2 msiipt/build/build.sh image export`
5. `deploy/docker-compose.yml`의 image 줄을 `13.4.1-fix2`로 변경

태그 이름은 `<버전>-fix`입니다. Docker Hub에 올린 태그는 다른 빌드로 덮어쓰지 않습니다. 같은 버전을 다시 빌드하면 `-fix2`처럼 새 이름을 붙입니다.

다음 Grafana 버전으로 옮기는 순서(예: 13.4.2):

1. `git checkout -b 13.4.2-fix v13.4.2` 후 `git checkout 13.4.1-fix -- msiipt`
2. `git diff v13.4.1 13.4.1-fix -- Dockerfile apps/advisor public/app/core/services/backend_srv.ts | git apply --3way`
3. 버전 변경: Dockerfile 라벨 3개, `build.sh`의 `VERSION`·`RELEASE_COMMIT`, `plugins.sh`의 `GRAFANA_VERSION`, `deploy/`와 `test/`의 `13.4.1`
4. 플러그인이 새 버전을 지원하는지, 더 새로운 버전이 있는지 확인: `https://grafana.com/api/plugins/<id>/versions?grafanaVersion=13.4.2`.
5. 전체 빌드 후 아래 테스트 실행

플러그인 추가·제거:

1. `plugins.tsv` 수정 후 `build/plugins.sh` 실행
2. 다시 빌드해서 서명이 없어진 플러그인은 Dockerfile의 `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS`에 추가
3. 새 플러그인은 `trivy rootfs data/plugins-bundled`로 검사하고, 외부 URL을 호출하는지 확인
4. 새 패널은 `test/browser/panels.js`에 예제를 추가(`e2e-plugins.sh`는 여기 있는 패널만 확인)
5. `deploy/GUIDE.md`의 플러그인 목록과 `deploy/docker-compose.yml`의 개수 수정

대시보드 수정:

1. `build/dashboards/make.py`를 고칩니다. 서버 지도는 `server-map.js`에 있습니다.
2. JSON을 다시 만듭니다: `python3 msiipt/build/dashboards/make.py msiipt/provisioning/dashboards/msiipt`
3. `msiipt/build/build.sh image export` 실행 후 `e2e-dashboards.sh`로 확인합니다.

Grafana 화면에서 고쳐 저장한 대시보드는 이미지를 바꿔도 남습니다. 단, 새 이미지에서 그 대시보드의 JSON이 달라졌으면 새 JSON으로 바뀝니다.

## 테스트

먼저 도구 이미지를 만듭니다. 로그와 작업 파일은 `$TMPDIR/msiipt-work/test`에 생기며, `WORK=`로 바꿀 수 있습니다.

```bash
podman build --platform linux/arm64 --pull=always -t localhost/e2e-tools:latest msiipt/test/tools
```

도구 이미지와 Redis, PostgreSQL 같은 보조 이미지는 Mac 아키텍처(arm64)로 받습니다. 받을 때 `--platform`을 붙이지 않습니다. 없으면 스크립트가 실행될 때 자동으로 받습니다(`e2e-plugins.sh`용은 모두 합쳐 약 2.1 GB, `e2e-dashboards.sh`용은 약 0.4 GB). amd64 에뮬레이션에서는 문제가 생깁니다.

- `redis:7-alpine`이 멈춥니다.
- tcpdump 캡처가 동작하지 않습니다.

amd64로 받는 것은 검사 대상 이미지와 `grafana/grafana:12.2.9` 둘입니다. `e2e-compose.sh`는 서버와 같게 `DOCKER_DEFAULT_PLATFORM=linux/amd64`로 실행하므로 12.2.9가 arm64이면 "no such image"로 실패합니다. 다른 스크립트는 12.2.9의 아키텍처와 상관없이 동작합니다.

```bash
podman pull --platform linux/amd64 docker.io/grafana/grafana:12.2.9
```

브라우저 테스트는 Grafana를 `http://grafana.e2e:<포트>`로 엽니다. 서버처럼 HTTPS 없이 여는 조건을 맞추기 위해서입니다. `localhost`나 `127.0.0.1`로 열면 브라우저가 HTTPS처럼 취급해서, 실제 서버에서만 나는 오류가 보이지 않습니다. 이때 브라우저가 다른 호스트로 보낸 요청도 함께 기록합니다.

| 스크립트 | 확인 내용 | 13.4.1-fix 결과 |
| --- | --- | --- |
| `test/e2e-basics.sh [이미지]` | Grafana 기본 기능: 계정과 폴더 권한, 대시보드 버전 복원, 수식(SQL 포함), 웹훅·메일 알림(한국어 템플릿, 서울 시간), 알림 중지 시간대, 상태 이력, CSV 다운로드, 스냅샷, 비밀번호 초기화, 재시작 | 33/33 |
| `test/e2e-official.sh [이미지] [묶음]` | Grafana 저장소의 Playwright 테스트를 이 이미지에 대해 실행(기본: smoke, dashboards, panels, alerting, various). 약 40분 걸립니다. | 502건 중 통과 459(재시도 후 통과 6 포함), 건너뜀 22, 실패 21(원인은 표 아래) |
| `test/e2e-airgap.sh [이미지]` | 인터넷이 없는 네트워크에서 기동해 외부로 나가는 DNS·패킷을 감시, 플러그인 23개 로드·서명, 데이터소스 백엔드, 설정·CSP, 메뉴의 모든 화면을 브라우저로 열기 | 58/58, 외부 패킷 0 |
| `test/e2e-compose.sh [새 compose 파일]` | 서버와 같은 방식(`podman compose`): 12.2.9 compose → 백업 → 새 compose로 업그레이드 → 데이터와 기본 데이터 소스 확인 → 브라우저 CSP 확인 → 롤백. `grafana` 컨테이너와 `grafana_grafana-data` 볼륨을 만들고 지우므로, 이미 있으면 실행하지 않습니다. **서버에서 돌리지 마세요.** | 36/36. 기존 12.2.9 파일에서 image 줄만 바꾼 compose도 36/36 |
| `test/e2e-postgres.sh [이미지]` | 실제 PostgreSQL 17로 12.2.9 → 13.4.1-fix: 12.2.9가 저장한 비밀번호로 연결, 쿼리, 알림 | 12/12 |
| `test/e2e-plugins.sh [이미지]` | 데이터소스마다 실제 서버를 인터넷 없는 네트워크에 띄우고(Prometheus, Loki, PostgreSQL, InfluxDB, Elasticsearch, Redis, CSV, SQLite) 같은 데이터를 넣어 확인: 쿼리, 대시보드, 편집기, Save & test, 패널 12개, 앱 3개, 편집 화면에서 모든 시각화를 하나씩 골라 보기, 플러그인을 연 뒤에도 한국어 화면이 유지되는지 | 157/157 |
| `test/e2e-dashboards.sh [이미지]` | 준비된 대시보드 4개를 실제 서버에 연결해 확인: PostgreSQL 9.6에 쌓은 서버 125대의 지표, PostgreSQL 13(Lock 대기 포함)과 그 안의 JSONB 컬럼, Redis(단일 서버, Sentinel, 마스터가 멈춘 뒤). 사본 저장, 컨테이너를 다시 만든 뒤에도 남는지, 아무것도 설정하지 않았을 때의 화면과, 좁은 화면(1366픽셀)에서 제목이나 숫자가 잘리지 않는지도 봅니다. | 114/114 |
| `test/plugin-diff.sh [이전] [새]` | 두 이미지가 오프라인에서 로드하는 플러그인 비교(업그레이드 시 사라지는 플러그인 확인) | — |

`e2e-official.sh`에서 건너뛴 22건은 Grafana가 원본에서 꺼 둔 테스트입니다. 실패한 21건의 원인은 다음과 같고, 이 이미지에서 고칠 것은 없습니다.

- **15건(대시보드 복원 8, 표 편집 5, 외부 공유 2):** Grafana의 테스트 서버에만 있는 설정이 필요합니다. `ENVS="GF_ENVIRONMENT_STACK_ID=12345 GF_PUBLIC_DASHBOARDS_ENABLED=true"`를 주고 실행하면 모두 통과합니다.
- **2건(`migrate-to-cloud`):** Grafana Cloud로 옮기는 기능입니다. 이 이미지에서는 껐습니다.
- **1건(`accessibility`의 `editPanel=12`):** News 패널이 읽는 외부 피드를 막아 두었습니다.
- **1건(`accessibility`의 `editPanel=6`):** Grafana의 "Firing" 글자가 배경과의 색 대비 기준에 못 미칩니다. 동작에는 영향이 없습니다.
- **1건(`nav-landing-page-narrow`):** Grafana 저장소의 테스트용 앱이 설치되어 있어야 합니다.
- **1건(`dashboard-time-zone`):** 표의 시간대가 바뀌기 전에 테스트가 값을 읽습니다. 읽기 전에 5초 기다리게 고친 사본은 3회 모두 통과했습니다(1회는 재시도 후).

## 알아둘 점

- **`13.4.0-fix`에서 뺀 플러그인:** 이 플러그인을 쓰는 대시보드는 해당 패널만 열리지 않습니다.
  - Business Calendar(캘린더 패널) 4.2.4: 한국어 화면에서 캘린더가 있는 대시보드를 열면, 새로고침할 때까지 Grafana의 다른 메뉴가 영어로 바뀝니다. Grafana와 공유하는 번역 객체를 자기 것처럼 초기화하기 때문입니다.
  - MySQL: 쓰지 않아서 뺐습니다. 13.1.8은 쿼리 빌더에 컬럼 목록이 나오지 않는 문제도 있습니다(grafana/grafana#139785). 12.2.9에는 기본 내장이므로, MySQL 데이터소스를 쓰는 환경을 옮길 때는 다시 넣어야 합니다.
- **패널 플러그인을 고른 기준:** 다음 중 하나이고, 13.4.1에서 오류 없이 동작하는 것만 넣었습니다.
  - 준비된 대시보드가 쓰는 것: Business Charts
  - 다운로드 1,000만 회 이상: Clock, Status Panel, D3 Gauge, Polystat, Datatable Panel, Treemap, Business Text, HTML graphics
  - 따로 요청받은 것: Business Variable, Canvas, Flow
- **다운로드 1,000만 회 이상이지만 넣지 않은 패널(2026-12-24 기준):**
  - Diagram 1.10.4: 편집 화면에서 고르면 새로고침할 때까지 오류 문구가 나옵니다(`Error rendering diagram`).
  - Gantt 0.8.1: 오류로 뜨지 않습니다. 대신 기본 패널 State timeline을 씁니다.
  - Bubble Chart 2.0.1, Service Dependency Graph 4.2.0: 그림이 비거나 깨집니다.
  - Plotly panel 0.5.0: 2021년 이후 업데이트가 없습니다. 대신 Business Charts를 씁니다.
  - TrackMap 3.0.2: 배경 지도를 인터넷에서 받습니다.
- **넣지 않은 데이터소스:** Infinity 4.1.9, OpenSearch 2.34.9는 취약점이 있습니다(HIGH 6건씩).
- **Grafana 13에서 빠진 데이터소스:** mssql, tempo, jaeger, zipkin, opentsdb, cloudwatch, azure-monitor, stackdriver, pyroscope, parca는 13부터 기본 내장이 아닙니다. 시작할 때 grafana.com에서 받는 방식이라 이 이미지에는 없습니다. 필요하면 `plugins.tsv`에 추가해야 합니다. 함께 빠진 loki는 넣었습니다.
- **Redis 데이터 소스:** 이름 `Redis`, uid `redis`로 항상 만들어집니다. `REDIS_URL`이 없으면 연결 안 됨으로만 표시됩니다. 빈 볼륨으로 처음 띄우면 다음 재시작까지 기본 데이터 소스로 표시됩니다. Grafana가 처음 만든 데이터 소스를 기본으로 정하기 때문입니다. 그동안 Clock처럼 쿼리가 없는 패널에 빨간 경고가 보이는데, 다른 데이터 소스를 기본으로 지정하면 사라집니다. 데이터 소스가 이미 있는 볼륨에서는 기본값이 바뀌지 않습니다.
- **브라우저 차단(CSP):** 외부 호스트가 없어서 Geomap 배경지도와 외부 URL 이미지가 막힙니다. Flow 패널은 새로 추가하면 GitHub의 기본 예제를 받지 못해 빨간 오류 상자가 보입니다. 패널 옵션에 SVG와 YAML을 직접 붙여 넣으면 정상으로 나옵니다. 내부 서버를 허용하려면 `GF_SECURITY_CONTENT_SECURITY_POLICY_TEMPLATE`을 덮어써서 img-src·connect-src에 추가합니다.
- **HTTP 접속:** HTTPS 없이 열면 브라우저가 클립보드 같은 일부 기능을 주지 않습니다. Grafana 자체는 대체 코드가 있어 정상입니다. 플러그인에서는 다음 버튼만 동작하지 않습니다.
  - Metrics Drilldown: "Save query", 패널 메뉴의 "Copy URL"
  - Business Text, Business Variable: 복사 버튼
- **Mattermost 알림:** 전용 항목은 없고 Slack 방식의 Webhook URL에 Mattermost 주소를 넣으면 됩니다. Mattermost 12.2.1로 확인했습니다. 순서는 `deploy/GUIDE.md` 4장에 있습니다.
- **메일 알림 수신자:** 주소만 적습니다. `홍길동 <a@example.com>`처럼 이름에 한글이 들어가면 발송에 실패합니다(grafana/grafana#140908). 메일 제목과 본문의 한글은 정상입니다.
- **Grafana Advisor:** 플러그인의 업데이트·지원 종료 여부는 확인하지 않습니다(카탈로그 필요). 나머지 검사는 동작하며, 이 이미지에서는 다음 항목이 항상 나옵니다.
  - 서명 없는 플러그인 7개(낮음): 위에서 다시 빌드한 플러그인입니다. 정상입니다.
  - `secret_key` 기본값 사용(높음): 데이터소스 비밀번호를 암호화하는 키입니다. 운영 중에 바꾸면 저장된 비밀번호를 읽지 못해 데이터소스마다 비밀번호를 다시 입력해야 합니다.
- **카탈로그 오류 로그:** 관리 > 플러그인 화면을 열면 로그에 `/api/gnet/plugins ... 502`가 찍힙니다. grafana.com 카탈로그를 막아 둔 결과입니다.
- **셸 없음(distroless):** `podman exec -it grafana sh`는 안 됩니다. `podman exec grafana grafana cli admin reset-admin-password '<새 비밀번호>'`처럼 grafana 바이너리를 직접 실행합니다.
- **플러그인 우선순위:** 볼륨의 `plugins/`에 넣은 플러그인도 로드되며, 같은 ID의 번들 플러그인보다 먼저 쓰입니다.
- **백업:** SQLite WAL 모드가 켜져 있으니 컨테이너를 내린 뒤 볼륨 전체를 받습니다(`podman volume export`). 정상 종료한 뒤에도 최근 변경이 `grafana.db-wal`에 남아 있을 수 있어, `grafana.db`만 복사하면 빠집니다.
