#!/usr/bin/env bash
# Checks everyday features of Grafana itself on a network with no internet: accounts and folder permissions,
# expressions, alert notifications by webhook and mail, snapshots, CSV download (browser/pw-basics.js), then
# the documented password reset and a restart. Grafana's own suites (e2e-official.sh) cover the rest.
# Usage: e2e-basics.sh [image, default docker.io/msiipt/grafana:13.4.1-fix]
#   KEEP=1 leaves everything running afterwards, to look at Grafana on http://127.0.0.1:13200 (admin / new-Pass-1)
set -uo pipefail
IMAGE="${1:-docker.io/msiipt/grafana:13.4.1-fix}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
SHOTS="$SP/basics/shots"
mkdir -p "$SHOTS"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
NET=gf-basics
SUBNET=10.89.79.0/24
GF_IP=10.89.79.10
PORT=13200
BASE="http://127.0.0.1:${PORT}"
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
PLAYWRIGHT_CORE="${PLAYWRIGHT_CORE:-$SP/pw/node_modules/playwright-core}"
[ -d "$PLAYWRIGHT_CORE" ] || npm install --prefix "$SP/pw" --ignore-scripts --no-audit --no-fund --silent playwright-core

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
cleanup() {
  $P rm -f -v gfb-relay gfb-grafana gfb-recv >/dev/null 2>&1
  $P network rm -f "$NET" >/dev/null 2>&1
}
wait_up() { local i; for i in $(seq 1 100); do curl -fsS --max-time 3 "$BASE/api/health" 2>/dev/null && return 0; sleep 3; done; return 1; }
get() { curl -sS --max-time 30 -u "admin:$1" "$BASE$2" 2>/dev/null; }

cleanup
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" --subnet "$SUBNET" "$NET" >/dev/null
$P run -d --name gfb-recv --network "$NET" --network podman -p "127.0.0.1:$((PORT + 1)):8080" -v "$HERE/fixtures/receiver.js:/receiver.js:ro" \
  localhost/e2e-tools:latest node /receiver.js >/dev/null || { echo "FAIL  start gfb-recv"; cleanup; exit 1; }
$P run -d --name gfb-grafana --network "$NET" --ip "$GF_IP" --platform linux/amd64 \
  -e GF_SMTP_ENABLED=true -e GF_SMTP_HOST=gfb-recv:2525 "$IMAGE" >/dev/null || { echo "FAIL  start gfb-grafana"; cleanup; exit 1; }
$P run -d --name gfb-relay --network "$NET" --network podman -p "127.0.0.1:${PORT}:3000" localhost/e2e-tools:latest \
  socat TCP-LISTEN:3000,fork,reuseaddr "TCP:${GF_IP}:3000" >/dev/null || { echo "FAIL  start gfb-relay"; cleanup; exit 1; }
h=$(wait_up); check "Grafana up" $? "$(echo "$h" | jq -c '{version,commit}' 2>/dev/null)"

(cd "$HERE/browser" && node pw-basics.js "$PLAYWRIGHT_CORE" "$BASE" "http://127.0.0.1:$((PORT + 1))" "$SHOTS") 2>&1 | tee "$SP/basics/browser.log"
pass=$((pass + $(grep -c '^PASS' "$SP/basics/browser.log"))); fail=$((fail + $(grep -c '^FAIL' "$SP/basics/browser.log")))
grep -q '^DONE' "$SP/basics/browser.log"; check "browser run finished" $? ""

echo "== password reset and restart"
$P exec gfb-grafana grafana cli admin reset-admin-password new-Pass-1 >/dev/null 2>&1; check "grafana cli resets the admin password" $? ""
get new-Pass-1 /api/user | jq -e '.login == "admin"' >/dev/null; check "the new password works" $? ""
get admin /api/user | jq -e '.login == "admin"' >/dev/null; [ $? -ne 0 ]; check "the old one no longer does" $? ""
before=$(get new-Pass-1 "/api/search?limit=100" | jq -c 'map(.uid) | sort')
$P stop -t 30 gfb-grafana >/dev/null; code=$($P inspect gfb-grafana --format '{{.State.ExitCode}}'); [ "$code" = 0 ]; check "stops cleanly" $? "exit code $code"
$P start gfb-grafana >/dev/null; wait_up >/dev/null; check "starts again" $? ""
after=$(get new-Pass-1 "/api/search?limit=100" | jq -c 'map(.uid) | sort'); [ -n "$before" ] && [ "$before" = "$after" ]; check "folders and dashboards are still there" $? "$after"
r=""; for i in $(seq 1 30); do
  r=$(get new-Pass-1 /api/prometheus/grafana/api/v1/rules | jq -r '[.data.groups[]?.rules[]? | select(.health == "ok" and .lastEvaluation > "2000")] | length'); [ "$r" = 4 ] && break; sleep 3
done; [ "$r" = 4 ]; check "alert rules run again" $? "$r of 4 evaluated"

$P logs gfb-grafana > "$SP/basics/grafana.log" 2>&1
echo "INFO  error-level log lines: $(grep -cE 'level=(error|crit)' "$SP/basics/grafana.log")"
grep -E 'level=(error|crit)' "$SP/basics/grafana.log" | sed -E 's/^logger=([^ ]+) (.*)t=[^ ]+ level=([a-z]+) /  [\3] \1 \2/' | cut -c1-240 | sort | uniq -c | sort -rn | head -10
[ -n "${KEEP:-}" ] && { echo "INFO  containers kept at $BASE"; exit 0; }
cleanup
echo "RESULT  pass=$pass fail=$fail   (screenshots: $SHOTS)"
[ "$fail" -eq 0 ]
