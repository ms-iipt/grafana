# Grafana 13.4.1 사용 안내

`msiipt/grafana:13.4.1-fix` 이미지에 들어 있는 것과 쓰는 방법입니다. 업그레이드 전에 하는 백업은 같은 폴더의 `README.md`에, 띄우는 방법은 `docker-compose.yml` 위쪽 주석에 있습니다.

메뉴 이름은 영어 화면 기준이고, 괄호 안은 한국어 화면의 이름입니다. 화면을 한국어로 바꾸려면 오른쪽 위 사람 그림 → **Profile**(프로필) → **Language**(언어)에서 고르고 **Save preferences**(기본 설정 저장)를 누릅니다.

## 1. 준비된 대시보드 네 개

**Dashboards**(대시보드) → **기본 대시보드** 폴더에 있습니다. 원래 쓰던 대시보드는 그대로 있고, 이 폴더가 더해집니다.

| 대시보드 | 보여 주는 것 | 연결하는 방법 |
| --- | --- | --- |
| 서버 모니터링 | 일별 테이블(`history_날짜`)에 쌓인 서버 지표 | 화면 위쪽 **PostgreSQL**에서 지표가 들어 있는 DB를 고릅니다. |
| PostgreSQL 모니터링 | PostgreSQL 서버 한 대의 Connection, 실행 중인 쿼리, Lock, 용량 | 화면 위쪽 **PostgreSQL**에서 볼 DB를 고릅니다. |
| JSON 데이터 조회 | PostgreSQL의 JSONB 컬럼을 Key - Value, 컬럼, 그래프로 보는 예시 | 처음에는 예제 데이터가 나옵니다. 화면 위쪽 **JSON 데이터**에서 테이블을 고르면 실제 데이터로 바뀝니다. |
| Redis 모니터링 | Redis 서버 한 대의 실시간 상태(Sentinel 가능) | `docker-compose.yml`에 `REDIS_URL`을 적고 다시 띄웁니다. 예시가 그 파일에 주석으로 들어 있습니다. |

대시보드마다 위쪽의 **설정 방법**을 누르면 자세한 설명이 나옵니다.

### 볼 DB 추가하기

1. **Connections → Data sources**(연결 → 데이터 소스)에서 **Add new data source**(새 데이터 소스 추가)를 누르고 **PostgreSQL**을 고릅니다.
2. `Host URL`(예: `10.0.0.5:5432`), `Database name`, `Username`, `Password`를 넣습니다.
3. **Save & test**(저장 및 테스트)를 누릅니다. SSL 오류가 나오면 `TLS/SSL Mode`를 `disable`로 바꾸고 다시 누릅니다.

PostgreSQL 모니터링에서 다른 접속의 쿼리까지 보려면, DB 관리자가 그 계정에 권한을 한 번 줘야 합니다.

```sql
GRANT pg_monitor TO 계정이름;
```

이 권한은 PostgreSQL 10부터 있습니다. 9.6에서는 관리자(superuser) 계정으로 연결했을 때만 보입니다.

### 서버를 종류별로 나누기

서버 종류마다 대시보드를 하나씩 두면, 화면이 짧아지고 DB에서 읽는 양도 줄어듭니다.

1. 서버 모니터링의 **서버 검색**에 그 종류의 이름 일부를 넣습니다. 여러 개는 쉼표로 나누고, 뺄 이름은 앞에 `-`를 붙입니다. 예: `web, was, -dev`
2. **Edit**(편집)을 누르고, **Save**(저장) 옆 화살표에서 **Save as copy**(사본으로 저장)를 고릅니다.
3. 이름을 바꿔 저장합니다. 지금 고른 서버, 지표, 경고 기준이 사본의 기본값이 됩니다.

### 고친 내용과 되돌리기

- 화면에서 고쳐 저장한 내용은 컨테이너를 다시 만들어도 남습니다.
- 나중에 다른 이미지로 바꿨을 때, 그 이미지에 든 대시보드가 달라졌으면 새것으로 바뀝니다. 많이 고칠 대시보드는 사본으로 저장해 두세요.
- 처음 상태로 되돌리려면 **Dashboards → New → Import dashboard**(대시보드 → 신규 → 대시보드 가져오기)에서 `dashboards/` 폴더의 파일을 올립니다. **Folder**(폴더)를 `기본 대시보드`로 고르고 **Import (Overwrite)** 를 누릅니다.

## 2. PostgreSQL에 쌓은 로그와 JSON 보기

JSON을 바로 살펴보려면 **JSON 데이터 조회** 대시보드를 쓰면 됩니다. 이 절은 패널을 직접 만드는 방법입니다.

아래 SQL은 예시입니다. 테이블 이름 `app_log`와 열 이름(`ts`, `level`, `service`, `host`, `message`, `detail`)을 실제 이름으로 바꾸세요. `detail`은 `jsonb` 열입니다.

### 로그 패널 만들기

1. **Dashboards → New → New dashboard**(대시보드 → 신규 → 새 대시보드)를 누릅니다.
2. 오른쪽 **Add**(추가) 창에서 **Panel**(패널)의 **+** 를 누르고, 생긴 패널의 **Configure visualization**(시각화 구성)을 누릅니다.
3. 아래쪽 데이터 소스 목록에서 로그가 있는 PostgreSQL을 고릅니다. 그 오른쪽 아래의 **Code**를 누르고 SQL을 붙여 넣은 뒤 **Run query**를 누릅니다.
4. 오른쪽 **All visualizations**(모든 시각화)에서 **Logs**를 고릅니다.
5. 오른쪽 옵션에서 **Show timestamps**(타임스탬프 표시), **Enable log details**(로그 세부 정보 활성화), **Show controls**(컨트롤 표시)를 켭니다.
6. 오른쪽 위 **Save**(저장)로 대시보드를 저장합니다.

```sql
SELECT ts AS time, detail::text AS line, level, service, host
FROM app_log
WHERE $__timeFilter(ts)
ORDER BY ts DESC
LIMIT 500
```

- **본문:** 시간 다음에 오는 첫 번째 글자 열이 로그 본문이 됩니다. JSON이 아니라 문장을 보려면 `detail::text` 대신 `message`를 씁니다.
- **수준:** 열 이름이 `level`이면 info, warn, error에 색이 붙고 수준별로 거를 수 있습니다. 다른 이름이면 `AS level`을 붙입니다.
- **자세히 보기:** 줄을 누르면 나머지 열이 펼쳐집니다.
- **긴 줄:** **Wrap lines**(줄 바꿈)를 켜면 끝까지 보입니다. 그 아래에 생기는 **Prettify JSON**(JSON을 보기 좋게 정리)까지 켜면 JSON이 들여쓰기로 펼쳐집니다.
- **검색:** 패널 오른쪽의 돋보기는 불러온 줄(위 예시는 500줄) 안에서만 찾습니다. DB 전체에서 찾으려면 아래처럼 검색 칸을 만듭니다.

### 검색 칸 만들기

1. **Edit**(편집)을 누르고, 오른쪽의 파란 **+** 로 **Add**(추가) 창을 연 뒤 **Variable**(변수) → **Textbox**(텍스트 상자)를 고릅니다.
2. **Name**(이름)에 `search`, **Label**(라벨)에 `찾을 말`을 넣습니다.
3. SQL의 `WHERE` 줄 아래에 한 줄을 더합니다.

```sql
  AND detail::text ILIKE '%' || ${search:sqlstring} || '%'
```

이 검색은 고른 시간 범위의 행을 모두 읽습니다. 로그가 많으면 시간 범위를 먼저 좁히세요.

### JSON을 표로 보기

SQL에서 필요한 키를 열로 꺼내면 정렬과 필터가 됩니다. 시각화는 **Table**을 고릅니다.

```sql
SELECT ts, level, message,
  detail->>'user' AS "사용자",
  (detail->>'status')::int AS "상태 코드",
  detail#>>'{request,ip}' AS "접속 IP"
FROM app_log
WHERE $__timeFilter(ts)
ORDER BY ts DESC
LIMIT 500
```

- **안쪽 키:** `detail#>>'{request,ip}'`처럼 쓰면 `request` 안의 `ip`를 꺼냅니다.
- **JSON 그대로:** 오른쪽 옵션의 **Cell type**(셀 유형)을 **JSON View**(JSON 보기)로 바꾸고 **Cell value inspect**(셀 값 점검)를 켭니다. 칸의 눈 모양을 누르면 JSON 전체가 펼쳐집니다.
- **열마다 거르기, 쪽 나누기:** 오른쪽 옵션에서 **Column filter**(열 필터)와 **Enable pagination**을 켭니다.
- **CSV로 저장:** 패널 오른쪽 위의 점 세 개를 눌러 **Inspect → Data**(검사 → 데이터)를 열고 **Download CSV**(CSV 다운로드)를 누릅니다. Excel로 열 파일이면 먼저 **Data options**(데이터 옵션)를 펼쳐 **Download for Excel**(Excel용으로 다운로드)을 켭니다. 켜지 않으면 Excel에서 한글이 깨집니다.

### 시간이 9시간 어긋날 때

시간 열이 시간대 없는 형식(`timestamp`)이고 한국 시간으로 저장돼 있으면, Grafana가 UTC로 읽어서 9시간 뒤로 보입니다. SQL을 이렇게 바꿉니다. 시간 열의 인덱스도 그대로 쓰입니다.

```sql
SELECT ts AT TIME ZONE 'Asia/Seoul' AS time, detail::text AS line, level
FROM app_log
WHERE ts BETWEEN ($__timeFrom()::timestamptz AT TIME ZONE 'Asia/Seoul')
             AND ($__timeTo()::timestamptz AT TIME ZONE 'Asia/Seoul')
ORDER BY ts DESC
LIMIT 500
```

## 3. Loki를 쓰게 되면

이미지에는 Loki에 연결하는 기능만 있고 Loki 서버는 없습니다. Loki 서버와, 로그를 Loki로 보내는 수집기(예: Grafana Alloy)를 따로 띄워야 합니다. Grafana 이미지는 다시 만들지 않아도 됩니다.

1. **Connections → Data sources**에서 **Loki**를 추가하고 `URL`에 `http://<Loki 서버>:3100`을 넣습니다.
2. **Drilldown → Logs**(드릴다운 → 로그)에서 쿼리 없이 로그를 살펴봅니다. 서비스별 로그 양, 수준, 라벨로 좁혀 갈 수 있습니다. PostgreSQL에 쌓은 로그는 여기에 나오지 않습니다.
3. 쿼리를 직접 쓰려면 **Explore**(탐색)를 씁니다.

## 4. 알림을 Mattermost로 보내기

Mattermost 항목은 따로 없지만 Slack 방식이 그대로 통합니다. Mattermost 12.2.1로 확인했습니다.

1. Mattermost에서 **Incoming Webhook**을 만들고 주소를 복사합니다.
2. **Alerting → Notification configuration → Contact points**(경고 → 알림 설정 → 연락처)에서 **New contact point**(새 연락처)를 누릅니다.
3. **Integration**(통합)을 `Slack`으로 바꾸고 **Webhook URL**에 주소를 넣습니다. `Recipient`와 `Token`은 비워 둡니다.
4. **Test**(테스트)로 확인하고 **Save contact point**(연락처 저장)를 누릅니다.
5. 알림 규칙에서 이 연락처를 고르거나, **Notification policies**(알림 정책)의 기본 정책에 지정합니다.

- **링크 주소:** 알림에 든 링크가 `http://localhost:3000`으로 나가지 않게 하려면 `docker-compose.yml`에 `GF_SERVER_ROOT_URL: http://<서버 IP>:8080/`을 넣습니다.
- **채널 전체 호출:** **Optional Slack settings**의 `Text Body` 첫 줄에 `@channel`을 쓰고, 다음 줄에 `{{ template "default.message" . }}`를 씁니다. `Mention Channel` 항목은 Mattermost에서 동작하지 않습니다.
- **메일 알림:** 받는 사람은 주소만 적습니다. `홍길동 <a@example.com>`처럼 한글 이름을 붙이면 발송에 실패합니다.

## 5. 들어 있는 플러그인 23개

모두 이 Grafana 버전에서 인터넷 없이 동작하는 것을 확인했습니다. Grafana에 원래 있는 패널(Time series, Stat, Table, Logs, State timeline, Heatmap 등)은 이 목록과 따로 있습니다.

**데이터 연결 8개**

- PostgreSQL
- Redis (단일 서버, Sentinel)
- SQLite
- Prometheus
- Loki
- InfluxDB
- Elasticsearch
- CSV

**앱 3개**

- Logs Drilldown: Loki 로그를 쿼리 없이 살펴보기
- Metrics Drilldown: Prometheus 지표를 쿼리 없이 살펴보기
- Grafana Advisor: Grafana 설정과 연결 상태 점검

**패널 12개**

- Polystat: 서버 여러 대를 벌집 모양으로 한눈에
- Status Panel: 여러 값을 정상, 경고, 위험 한 칸으로
- D3 Gauge: 바늘 계기판
- Treemap: 면적으로 보는 비중
- Datatable Panel: 전체 검색과 쪽 나누기가 되는 표
- Clock: 시계, 남은 시간
- Business Charts: Apache ECharts로 직접 그리는 차트 (서버 모니터링의 서버 지도가 이 패널입니다)
- Business Text: 조회 결과를 문장, 마크다운, HTML로 꾸며 보여 주기
- Business Variable: 대시보드 안에 놓는 필터 목록
- Canvas: 그림 위에 값을 자유롭게 배치
- Flow: SVG 구성도의 도형에 값 연결
- HTML graphics: HTML·CSS·SVG에 값 넣기

## 6. 빠르게 쓰기

- **시간 범위와 새로고침:** 범위를 짧게, 새로고침은 1분 이상으로 둡니다. 화면을 띄워 둔 사람 수만큼 쿼리가 나갑니다.
- **SQL:** 항상 `$__timeFilter(시간 열)`과 `LIMIT`을 넣습니다. 시간 열에 인덱스가 있으면 가장 효과가 큽니다. 그래프는 `$__timeGroupAlias(시간 열, $__interval)`로 묶어서 점을 줄입니다.
- **DB 접속 수:** 데이터 소스 설정의 `Max open`은 기본값이 100입니다. 다른 업무와 함께 쓰는 DB라면 10~20으로 줄입니다.
- **서버 모니터링:** 그래프는 지금 값이 높은 10대만 그립니다. **그래프 표시**를 늘릴수록 DB에서 읽는 양이 늘어납니다.
- **Redis 모니터링:** 화면을 열어 둔 사람마다 1초에 명령 두 개쯤을 Redis에 보냅니다. Client가 1,000개일 때 Redis 처리 시간의 0.1%도 쓰지 않습니다. Client가 수천 개를 넘으면 **Clients** 섹션을 접어 두세요. 접으면 가장 무거운 `CLIENT LIST`를 보내지 않습니다.
- **JSON 데이터 조회:** 큰 테이블이면 **시간 컬럼**에서 Index가 있는 컬럼을 고릅니다. Index가 없으면 테이블 전체를 읽습니다.
- **Grafana 저장소:** 기본 저장소(SQLite)를 그대로 쓰면 됩니다. 30명이 동시에 대시보드를 여는 시험에서 외부 PostgreSQL을 쓸 때보다 빨랐습니다.

## 7. 이 환경에서 안 되는 것

**인터넷이 없어서 안 되는 것**

- Geomap의 배경 지도
- News 패널
- grafana.com 번호나 주소로 대시보드 가져오기 (JSON 파일을 올리는 방법은 됩니다)
- 화면에서 플러그인 추가 설치하기
- 문서 링크
- Flow 패널의 기본 예제 (패널을 처음 추가하면 분홍색 오류 상자가 보입니다. 옵션에 SVG와 YAML을 직접 붙여 넣으면 사라집니다)

**HTTPS가 아니라서 안 되는 것**

- Metrics Drilldown의 `Save query`, `Copy URL`
- Business Text, Business Variable의 복사 버튼 (글자를 직접 선택해 복사하면 됩니다)

**사내 서버의 그림을 패널에 넣을 때**

다른 서버의 그림은 브라우저에서 막히게 해 두었습니다. 허용하려면 `docker-compose.yml`의 `environment:`에 아래 한 줄을 넣고, `http://10.0.0.9`를 그림이 있는 서버 주소로 바꿉니다. 포트가 있으면 포트까지 적습니다.

```yaml
      GF_SECURITY_CONTENT_SECURITY_POLICY_TEMPLATE: "script-src 'self' 'unsafe-eval' 'unsafe-inline' 'strict-dynamic' $$NONCE;object-src 'none';font-src 'self';style-src 'self' 'unsafe-inline' blob:;img-src 'self' data: blob: http://10.0.0.9;base-uri 'self';connect-src 'self' ws://$$ROOT_PATH wss://$$ROOT_PATH;manifest-src 'self';media-src 'none';form-action 'self' $$FORM_ACTION_ADDITIONAL_HOSTS;"
```
