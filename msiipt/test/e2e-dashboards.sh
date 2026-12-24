#!/usr/bin/env bash
# Checks the dashboards that come with the image against real servers on a network with no internet: the server
# metrics in PostgreSQL 9.6, PostgreSQL 13 itself and a JSON column in it, and Redis, first directly and then
# through Sentinel with a failover. Also that what users save in them is still there after `compose down` and
# `up`, and how they look with nothing configured and on a narrow screen. browser/pw-dashboards.js reads what a
# browser shows.
# Usage: e2e-dashboards.sh [image, default docker.io/msiipt/grafana:13.4.1-fix]
#   KEEP=1 leaves everything running afterwards, to look at Grafana on http://127.0.0.1:13400 (admin / admin)
set -uo pipefail
IMAGE="${1:-docker.io/msiipt/grafana:13.4.1-fix}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
SHOTS="$SP/dashboards/shots"
mkdir -p "$SHOTS"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
NET=gf-dash
SUBNET=10.89.80.0/24
VOL=gf-dash-data
PORT=13400
BASE="http://127.0.0.1:${PORT}"
BARE="http://127.0.0.1:$((PORT + 1))"
# Grafana expands variables in its files, and compose does too: the password has everything that could go wrong.
SECRET='p$a${HOME}s@:/#s'
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
PLAYWRIGHT_CORE="${PLAYWRIGHT_CORE:-$SP/pw/node_modules/playwright-core}"
[ -d "$PLAYWRIGHT_CORE" ] || npm install --prefix "$SP/pw" --ignore-scripts --no-audit --no-fund --silent playwright-core

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
cleanup() {
  $P rm -f -v gf-dash-relay gf-dash-grafana gf-dash-bare-relay gf-dash-bare gf-dash-sentinel gf-dash-replica gf-dash-redis gf-dash-pg96 gf-dash-pg13 >/dev/null 2>&1
  $P network rm -f "$NET" >/dev/null 2>&1; $P volume rm -f "$VOL" >/dev/null 2>&1
}
run() { local name="$1"; shift; $P run -d --name "$name" --network "$NET" "$@" >/dev/null || { echo "FAIL  start $name"; cleanup; exit 1; }; }
# $1 container name, $2 its address, $3 port on this machine
relay() { $P run -d --name "$1" --network "$NET" --network podman -p "127.0.0.1:$3:3000" localhost/e2e-tools:latest socat TCP-LISTEN:3000,fork,reuseaddr "TCP:$2:3000" >/dev/null; }
retry() { local i; for i in $(seq 1 60); do "$@" </dev/null >/dev/null 2>&1 && return 0; sleep 2; done; return 1; }
up() { local h i; for i in $(seq 1 100); do h=$(curl -fsS --max-time 3 "$1/api/health" 2>/dev/null) && { echo "$h" | jq -c '{version,database}'; return 0; }; sleep 3; done; return 1; }
browser() {
  (cd "$HERE/browser" && node pw-dashboards.js "$PLAYWRIGHT_CORE" "$@" "$SHOTS") 2>&1 | tee "$SP/dashboards/$1.log"
  pass=$((pass + $(grep -c '^PASS' "$SP/dashboards/$1.log"))); fail=$((fail + $(grep -c '^FAIL' "$SP/dashboards/$1.log")))
  grep -q '^DONE' "$SP/dashboards/$1.log"; check "browser run finished ($1)" $? ""
}

cleanup
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" --subnet "$SUBNET" "$NET" >/dev/null
$P volume create "$VOL" >/dev/null
run gf-dash-pg96 -e POSTGRES_PASSWORD=pg-pass docker.io/library/postgres:9.6-alpine
run gf-dash-pg13 -e POSTGRES_PASSWORD=pg-pass -e POSTGRES_DB=shop docker.io/library/postgres:13-alpine -c shared_preload_libraries=pg_stat_statements
run gf-dash-redis --ip 10.89.80.21 docker.io/library/redis:7-alpine redis-server --requirepass "$SECRET" --masterauth "$SECRET"
run gf-dash-replica --ip 10.89.80.22 docker.io/library/redis:7-alpine redis-server --requirepass "$SECRET" --masterauth "$SECRET" --replicaof 10.89.80.21 6379
run gf-dash-sentinel docker.io/library/redis:7-alpine sh -c "printf 'port 26379\nsentinel monitor mymaster 10.89.80.21 6379 1\nsentinel auth-pass mymaster \"%s\"\nsentinel down-after-milliseconds mymaster 3000\nsentinel failover-timeout mymaster 10000\n' '$SECRET' > /tmp/sentinel.conf && exec redis-sentinel /tmp/sentinel.conf"
echo "== $IMAGE"
run gf-dash-grafana --ip 10.89.80.10 --platform linux/amd64 -v "$VOL:/var/lib/grafana" -e REDIS_URL=redis://10.89.80.21:6379 -e "REDIS_PASSWORD=$SECRET" "$IMAGE"
run gf-dash-bare --ip 10.89.80.11 --platform linux/amd64 "$IMAGE"
relay gf-dash-relay 10.89.80.10 "$PORT"; relay gf-dash-bare-relay 10.89.80.11 $((PORT + 1))

# The init server of the postgres image accepts local connections only, so TCP means ready.
retry $P exec gf-dash-pg96 pg_isready -h 127.0.0.1 -U postgres
$P exec -i gf-dash-pg96 psql -q -U postgres < "$HERE/fixtures/servers.sql" >/dev/null; check "PostgreSQL 9.6 with server metrics ready" $? "$($P exec gf-dash-pg96 psql -U postgres -tAc "SELECT count(*) || ' servers, ' || version() FROM hosts" | cut -c1-40)"
$P exec -d gf-dash-pg96 psql -q -U postgres -c "SELECT fill(kst() - interval '1 minute', kst(), '1 minute') \\watch 20" >/dev/null
$P exec gf-dash-redis redis-cli --no-auth-warning -a "$SECRET" set e2e 1 >/dev/null; check "Redis ready" $? ""
retry $P exec gf-dash-pg13 pg_isready -h 127.0.0.1 -U postgres
$P exec gf-dash-pg13 psql -q -U postgres -d shop -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION pg_stat_statements' -c "CREATE ROLE monitor LOGIN PASSWORD 'monitor-pass'" -c 'GRANT pg_monitor TO monitor' \
  -c "CREATE TABLE orders AS SELECT i AS id, md5(i::text) AS note FROM generate_series(1, 100000) i" \
  -c "SET timezone = 'Asia/Seoul'" -c "ALTER DATABASE shop SET timezone = 'Asia/Seoul'" \
  -c "CREATE TABLE \"App Log\" (\"Detail\" jsonb, other timestamp, \"created at\" timestamp)" -c "CREATE INDEX ON \"App Log\" (\"created at\")" \
  -c "INSERT INTO \"App Log\" SELECT jsonb_build_object('n', i, 'level', CASE WHEN i % 4 = 0 THEN 'ERROR' ELSE 'INFO' END, 'user', jsonb_build_object('ms', i * 2)) || CASE WHEN i = 7 THEN '{\"note\": \"needle\"}'::jsonb ELSE '{}' END, now(), now() - i * interval '5 minutes' FROM generate_series(1, 200) i" \
  -c 'GRANT SELECT ON "App Log" TO monitor'; check "PostgreSQL 13 ready" $? ""
# One session holds a table that another one waits for.
$P exec -d gf-dash-pg13 psql -q -U postgres -d shop -c "BEGIN; LOCK TABLE orders; SELECT pg_sleep(1800)" >/dev/null
sleep 1; $P exec -d gf-dash-pg13 psql -q -U postgres -d shop -c "UPDATE orders SET note = 'waits' WHERE id = 1" >/dev/null
h=$(up "$BASE"); check "Grafana up" $? "$h"
h=$(up "$BARE"); check "Grafana without any setting up" $? "$h"
sleep 5
browser first "$BASE"
browser bare "$BARE"

echo "== a new container on the same volume, now with Sentinel"
$P stop -t 30 gf-dash-grafana gf-dash-bare >/dev/null; $P rm gf-dash-grafana >/dev/null
run gf-dash-grafana --ip 10.89.80.10 --platform linux/amd64 -v "$VOL:/var/lib/grafana" -e REDIS_CLIENT=sentinel -e "REDIS_URL=gf-dash-sentinel:26379" -e REDIS_SENTINEL_NAME=mymaster -e "REDIS_PASSWORD=$SECRET" "$IMAGE"
h=$(up "$BASE"); check "Grafana up again" $? "$h"
sleep 5
browser again "$BASE"
$P stop -t 1 gf-dash-redis >/dev/null
browser failover "$BASE"

$P logs gf-dash-grafana > "$SP/dashboards/grafana.log" 2>&1
e=$(grep -E 'level=(error|crit)' "$SP/dashboards/grafana.log" | grep -iE 'provisioning|dashboard'); [ -z "$e" ]; check "no dashboard or provisioning error in Grafana's log" $? "$(echo "$e" | head -3 | cut -c1-300)"
[ -n "${KEEP:-}" ] && { echo "INFO  containers kept at $BASE"; exit 0; }
cleanup
echo "RESULT  pass=$pass fail=$fail   (screenshots: $SHOTS)"
[ "$fail" -eq 0 ]
