#!/usr/bin/env bash
# PostgreSQL is the only datasource in use: run the rebuilt PostgreSQL plugin against a real
# PostgreSQL server across the 12.2.9 → 13.4.1-fix upgrade, on an internal network with no internet.
# Usage: e2e-postgres.sh [new image, default docker.io/msiipt/grafana:13.4.1-fix]
set -uo pipefail
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
OLD=docker.io/grafana/grafana:12.2.9
NEW="${1:-docker.io/msiipt/grafana:13.4.1-fix}"
NL="${NEW##*:}"
PGIMG=docker.io/library/postgres:17-alpine
NET=gf-pg-net
VOL=gf-pg-data
B=http://gf-pg-grafana:3000
pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
C() { $P exec gf-pg-cli curl -sS -u admin:admin -H 'Content-Type: application/json' "$@" 2>/dev/null; }
# -v: the postgres image declares a volume, which would otherwise stay behind after every run.
cleanup() { $P rm -f -v gf-pg-grafana gf-pg-db gf-pg-cli >/dev/null 2>&1; }
wait_healthy() { for i in $(seq 1 150); do h=$(C --max-time 3 -f "$B/api/health") && { echo "$h"; return 0; }; sleep 3; done; $P logs --tail 20 gf-pg-grafana 2>&1 | sed 's/^/  LOG /' >&2; return 1; }
points() { jq '[.results.A.frames[]?.data.values[0] | length] | add // 0' 2>/dev/null; }
Q_TS='{"from":"now-3h","to":"now","queries":[{"refId":"A","datasource":{"uid":"UID"},"format":"time_series","rawQuery":true,"rawSql":"SELECT $__time(ts), host AS metric, value FROM cpu WHERE $__timeFilter(ts) ORDER BY 1"}]}'
Q_TABLE='{"from":"now-3h","to":"now","queries":[{"refId":"A","datasource":{"uid":"UID"},"format":"table","rawQuery":true,"rawSql":"SELECT host, round(avg(value)::numeric, 1) AS avg FROM cpu GROUP BY host ORDER BY host"}]}'
q() { C -X POST "$B/api/ds/query" -d "$(echo "$1" | sed "s/UID/$2/")"; }

cleanup; $P volume rm -f "$VOL" >/dev/null 2>&1; $P network rm -f "$NET" >/dev/null 2>&1
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" "$NET" >/dev/null && $P volume create "$VOL" >/dev/null
$P run -d --name gf-pg-db --network "$NET" -e POSTGRES_USER=grafana_ro -e POSTGRES_PASSWORD='pg-Secret-123' -e POSTGRES_DB=metrics "$PGIMG" >/dev/null
$P run -d --name gf-pg-cli --network "$NET" localhost/e2e-tools:latest sleep infinity >/dev/null
# Over TCP: while the image prepares the database, a temporary server already answers on the socket.
for i in $(seq 1 60); do $P exec gf-pg-db pg_isready -h 127.0.0.1 -U grafana_ro -d metrics >/dev/null 2>&1 && break; sleep 2; done
$P exec gf-pg-db psql -U grafana_ro -d metrics -q -v ON_ERROR_STOP=1 -c "CREATE TABLE cpu(ts timestamptz NOT NULL, host text, value double precision); INSERT INTO cpu SELECT now() - (i||' minutes')::interval, 'srv'||(i%3), 50+20*sin(i/5.0) FROM generate_series(0,119) i;" >/dev/null
check "postgres 17 ready with sample data" $? "rows=$($P exec gf-pg-db psql -U grafana_ro -d metrics -tAc 'select count(*) from cpu')"

echo "== 12.2.9"
$P run -d --name gf-pg-grafana --network "$NET" -v "$VOL:/var/lib/grafana" -e GF_PLUGINS_PREINSTALL_DISABLED=true "$OLD" >/dev/null
h=$(wait_healthy); check "12.2.9 up" $? "$(echo "$h" | jq -c '{version}')"
C -X POST "$B/api/datasources" -d '{"name":"PostgreSQL","type":"grafana-postgresql-datasource","access":"proxy","url":"gf-pg-db:5432","user":"grafana_ro","uid":"pg-main","isDefault":true,"jsonData":{"database":"metrics","sslmode":"disable","postgresVersion":1500},"secureJsonData":{"password":"pg-Secret-123"}}' >/dev/null
C -X POST "$B/api/datasources" -d '{"name":"PostgreSQL legacy type","type":"postgres","access":"proxy","url":"gf-pg-db:5432","user":"grafana_ro","uid":"pg-legacy","jsonData":{"database":"metrics","sslmode":"disable"},"secureJsonData":{"password":"pg-Secret-123"}}' >/dev/null
echo "INFO  stored types: $(C "$B/api/datasources" | jq -c '[.[] | {uid, type}]')"
n=$(q "$Q_TS" pg-main | points); [ "${n:-0}" -eq 120 ]; check "12.2.9: time series query" $? "points=$n"
RULE='{"uid":"pg-rule","title":"pg-rule","ruleGroup":"pg-group","folderUID":"pg-folder","orgID":1,"for":"0s","noDataState":"OK","execErrState":"Error","condition":"B",
 "data":[{"refId":"A","relativeTimeRange":{"from":3600,"to":0},"datasourceUid":"pg-main","model":{"refId":"A","format":"time_series","rawQuery":true,"rawSql":"SELECT $__time(ts), value FROM cpu WHERE host = '"'"'srv0'"'"' AND $__timeFilter(ts) ORDER BY 1"}},
  {"refId":"R","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__","model":{"refId":"R","type":"reduce","expression":"A","reducer":"mean"}},
  {"refId":"B","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__","model":{"refId":"B","type":"threshold","expression":"R","conditions":[{"evaluator":{"type":"gt","params":[1000]}}]}}]}'
C -X POST "$B/api/folders" -d '{"uid":"pg-folder","title":"PG"}' >/dev/null
C -X POST -H 'X-Disable-Provenance: true' "$B/api/v1/provisioning/alert-rules" -d "$RULE" | jq -e '.uid=="pg-rule"' >/dev/null 2>&1; check "12.2.9: alert rule on PostgreSQL created" $? ""
sleep 10
$P stop -t 30 gf-pg-grafana >/dev/null; $P rm gf-pg-grafana >/dev/null

echo "== $NL on the same volume, no environment"
$P run -d --name gf-pg-grafana --network "$NET" -v "$VOL:/var/lib/grafana" "$NEW" >/dev/null
h=$(wait_healthy); check "$NL up" $? "$(echo "$h" | jq -c '{version}')"
sleep 5
ps=$(C "$B/api/plugins/grafana-postgresql-datasource/settings"); echo "INFO  plugin: version=$(echo "$ps" | jq -r .info.version) signature=$(echo "$ps" | jq -r .signature)"
for uid in pg-main pg-legacy; do
  hl=$(C "$B/api/datasources/uid/$uid/health"); echo "$hl" | jq -e '.status=="OK"' >/dev/null 2>&1
  check "$NL: $uid health (password saved by 12.2.9)" $? "$(echo "$hl" | jq -c . | cut -c1-120)"
  n=$(q "$Q_TS" $uid | points); [ "${n:-0}" -eq 120 ]; check "$NL: $uid time series query (\$__time, \$__timeFilter)" $? "points=$n"
done
t=$(q "$Q_TABLE" pg-main | jq -c '.results.A.frames[0].data.values' 2>/dev/null); echo "$t" | jq -e '.[0] == ["srv0","srv1","srv2"]' >/dev/null 2>&1
check "$NL: table query" $? "$t"
echo "INFO  waiting for the alert rule to evaluate"; sleep 75
rs=$(C "$B/api/prometheus/grafana/api/v1/rules" | jq -r '[.data.groups[].rules[] | "\(.name):\(.health):\(.state)"] | join(",")' 2>/dev/null)
echo "$rs" | grep -q 'pg-rule:ok'; check "$NL: alert rule on PostgreSQL evaluates" $? "$rs"
e=$($P logs gf-pg-grafana 2>&1 | grep -E 'level=(error|crit)' | grep -iE 'postgres|plugin' | head -5)
[ -z "$e" ]; check "$NL: no PostgreSQL or plugin errors in the log" $? "$(echo "$e" | cut -c1-200)"
cleanup; $P volume rm -f "$VOL" >/dev/null 2>&1; $P network rm -f "$NET" >/dev/null 2>&1
echo "RESULT  pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
