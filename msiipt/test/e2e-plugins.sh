#!/usr/bin/env bash
# Checks that the bundled plugins work, not only that they load. Starts a real server for every datasource
# plugin on a network with no internet, puts the same rows in each (srv0, srv1 and srv2, averaging 10, 20
# and 30), then runs browser/pw-plugins.js: queries through Grafana, and what a browser shows for every
# datasource, panel, editor, settings page and app.
# Usage: e2e-plugins.sh [image, default docker.io/msiipt/grafana:13.4.1-fix]
#   KEEP=1 leaves everything running afterwards, to look at Grafana on http://127.0.0.1:13100 (admin / admin)
set -uo pipefail
IMAGE="${1:-docker.io/msiipt/grafana:13.4.1-fix}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
SHOTS="$SP/plugins/shots"
mkdir -p "$SHOTS"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
NET=gf-plugins
SUBNET=10.89.78.0/24
GF_IP=10.89.78.10
PORT=13100
BASE="http://127.0.0.1:${PORT}"
TOKEN=e2e-token
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
PLAYWRIGHT_CORE="${PLAYWRIGHT_CORE:-$SP/pw/node_modules/playwright-core}"
[ -d "$PLAYWRIGHT_CORE" ] || npm install --prefix "$SP/pw" --ignore-scripts --no-audit --no-fund --silent playwright-core

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
# -v: the influxdb and postgres images declare volumes, which would otherwise stay behind.
cleanup() {
  $P rm -f -v gf-plug-relay gf-plug-grafana gf-plug-cli gf-plug-csv gf-plug-redis gf-plug-es gf-plug-influx gf-plug-pg gf-plug-loki gf-plug-prom >/dev/null 2>&1
  $P network rm -f "$NET" >/dev/null 2>&1
}
run() { local name="$1"; shift; $P run -d --name "$name" --network "$NET" "$@" >/dev/null || { echo "FAIL  start $name"; cleanup; exit 1; }; }
retry() { local i; for i in $(seq 1 90); do "$@" </dev/null >/dev/null 2>&1 && return 0; sleep 2; done; return 1; }
cli() { $P exec -i gf-plug-cli curl -sS -f "$@"; }

cleanup
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" --subnet "$SUBNET" "$NET" >/dev/null
run gf-plug-prom docker.io/prom/prometheus:v3.8.0
run gf-plug-loki docker.io/grafana/loki:3.7.11
run gf-plug-pg -e POSTGRES_USER=e2e -e POSTGRES_PASSWORD=e2e-pass -e POSTGRES_DB=metrics docker.io/library/postgres:17-alpine
run gf-plug-influx -e DOCKER_INFLUXDB_INIT_MODE=setup -e DOCKER_INFLUXDB_INIT_USERNAME=e2e -e DOCKER_INFLUXDB_INIT_PASSWORD=e2e-pass-123 \
  -e DOCKER_INFLUXDB_INIT_ORG=e2e -e DOCKER_INFLUXDB_INIT_BUCKET=metrics -e DOCKER_INFLUXDB_INIT_ADMIN_TOKEN="$TOKEN" docker.io/library/influxdb:2-alpine
run gf-plug-es -e discovery.type=single-node -e xpack.security.enabled=false -e ES_JAVA_OPTS='-Xms512m -Xmx512m' docker.io/library/elasticsearch:8.19.0
run gf-plug-redis docker.io/library/redis:7-alpine
run gf-plug-csv docker.io/library/nginx:alpine
run gf-plug-cli localhost/e2e-tools:latest sleep infinity

echo "== same rows in every server"
now=$(date +%s)
# The init server of the postgres image accepts local connections only, so TCP means ready.
retry $P exec gf-plug-pg pg_isready -h 127.0.0.1 -U e2e -d metrics
$P exec gf-plug-pg psql -U e2e -d metrics -q -v ON_ERROR_STOP=1 -c "CREATE TABLE cpu(ts timestamptz NOT NULL, host text, value double precision);
  INSERT INTO cpu SELECT now() - (i||' minutes')::interval, 'srv'||(i%3), 10*(i%3+1) FROM generate_series(0,59) i;"
n=$($P exec gf-plug-pg psql -U e2e -d metrics -tAc 'SELECT COUNT(*) FROM cpu'); [ "$n" = 60 ]; check "PostgreSQL 17 ready" $? "rows=$n"

retry cli http://gf-plug-influx:8086/health
for i in $(seq 0 59); do echo "cpu,host=srv$((i % 3)) value=$((10 * (i % 3 + 1))) $((now - i * 60))"; done |
  cli -X POST "http://gf-plug-influx:8086/api/v2/write?org=e2e&bucket=metrics&precision=s" -H "Authorization: Token $TOKEN" --data-binary @-
check "InfluxDB 2 ready" $? "60 points written"

retry cli "http://gf-plug-es:9200/_cluster/health?wait_for_status=yellow"
for i in $(seq 0 59); do
  printf '{"index":{}}\n{"@timestamp":%s000,"host":"srv%s","value":%s}\n' "$((now - i * 60))" "$((i % 3))" "$((10 * (i % 3 + 1)))"
done > "$SP/plugins/es.ndjson"
cli -X PUT http://gf-plug-es:9200/e2e -H 'Content-Type: application/json' \
  -d '{"mappings":{"properties":{"@timestamp":{"type":"date"},"host":{"type":"keyword"},"value":{"type":"double"}}}}' >/dev/null
r=$(cli -X POST 'http://gf-plug-es:9200/e2e/_bulk?refresh=true' -H 'Content-Type: application/x-ndjson' --data-binary @- < "$SP/plugins/es.ndjson" | jq -c '{errors, items: (.items | length)}')
[ "$r" = '{"errors":false,"items":60}' ]; check "Elasticsearch 8.19 ready" $? "$r"

retry cli http://gf-plug-loki:3100/ready
# Loki makes the service name out of the job label, and wants the lines of a stream oldest first.
jq -n --argjson now "$now" '{streams: [range(3) as $h | {stream: {job: "e2e", host: "srv\($h)"}, values: [range(59; -1; -1)
    | select(. % 3 == $h) | ["\($now - . * 60)000000000", "level=info msg=\"cpu of srv\($h)\" value=\(10 * ($h + 1))"]]}]}' |
  cli -X POST http://gf-plug-loki:3100/loki/api/v1/push -H 'Content-Type: application/json' --data-binary @-
check "Loki 3.7 ready" $? "60 lines written"

retry $P exec gf-plug-redis redis-cli ping
$P exec gf-plug-redis redis-cli hset e2e-hash srv0 10 srv1 20 srv2 30 >/dev/null; check "Redis 7 ready" $? ""
printf 'host,value\nsrv0,10\nsrv1,20\nsrv2,30\n' | $P exec -i gf-plug-csv tee /usr/share/nginx/html/e2e.csv >/dev/null; check "CSV file served" $? "$(cli http://gf-plug-csv/e2e.csv | wc -l | tr -d ' ') lines"
retry cli 'http://gf-plug-prom:9090/-/ready'; check "Prometheus 3.8 ready" $? ""

echo "== $IMAGE"
START=$(date +%s)
$P run -d --name gf-plug-grafana --network "$NET" --ip "$GF_IP" --platform linux/amd64 "$IMAGE" >/dev/null || { echo "FAIL  start gf-plug-grafana"; cleanup; exit 1; }
DB="$SP/plugins/e2e.db"; rm -f "${DB:?}"
"${SQLITE3:-sqlite3}" "$DB" "CREATE TABLE cpu(host TEXT, value REAL); INSERT INTO cpu VALUES('srv0',10),('srv1',20),('srv2',30);" && chmod 644 "$DB"
$P cp "$DB" gf-plug-grafana:/var/lib/grafana/e2e.db
$P run -d --name gf-plug-relay --network "$NET" --network podman -p "127.0.0.1:${PORT}:3000" localhost/e2e-tools:latest \
  socat TCP-LISTEN:3000,fork,reuseaddr "TCP:${GF_IP}:3000" >/dev/null || { echo "FAIL  start gf-plug-relay"; cleanup; exit 1; }
h=""; for i in $(seq 1 100); do h=$(curl -fsS --max-time 3 "$BASE/api/health" 2>/dev/null) && break; sleep 3; done
[ -n "$h" ]; check "Grafana up" $? "after $(( $(date +%s) - START ))s $(echo "$h" | jq -c '{version,database}' 2>/dev/null)"
sleep 5

(cd "$HERE/browser" && node pw-plugins.js "$PLAYWRIGHT_CORE" "$BASE" "$SHOTS") 2>&1 | tee "$SP/plugins/browser.log"
pass=$((pass + $(grep -c '^PASS' "$SP/plugins/browser.log"))); fail=$((fail + $(grep -c '^FAIL' "$SP/plugins/browser.log")))
grep -q '^DONE' "$SP/plugins/browser.log"; check "browser run finished" $? ""

$P logs gf-plug-grafana > "$SP/plugins/grafana.log" 2>&1
# Expected: the plugin catalog is unreachable, and leaving a page cancels its queries.
e=$(grep -E 'level=(error|crit)' "$SP/plugins/grafana.log" | grep -iE 'plugin' | grep -vE '/api/gnet/|context canceled')
[ -z "$e" ]; check "no plugin errors in Grafana's log" $? "$(echo "$e" | head -3 | cut -c1-300)"
echo "INFO  error-level log lines: $(grep -cE 'level=(error|crit)' "$SP/plugins/grafana.log")"
grep -E 'level=(error|crit)' "$SP/plugins/grafana.log" | sed -E 's/^logger=([^ ]+) t=[^ ]+ level=([a-z]+) /  [\2] \1 /' | cut -c1-240 | sort | uniq -c | sort -rn | head -10

[ -n "${KEEP:-}" ] && { echo "INFO  containers kept at $BASE"; exit 0; }
cleanup
echo "RESULT  pass=$pass fail=$fail   (screenshots: $SHOTS)"
[ "$fail" -eq 0 ]
