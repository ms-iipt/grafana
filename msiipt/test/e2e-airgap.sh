#!/usr/bin/env bash
# Air-gapped end-to-end check. Runs the plugin and datasource checks in e2e-checks.inc, while the
# pod sits on a podman network with no route to the internet; the host reaches Grafana through a
# relay container. A tcpdump sidecar in the pod records every DNS query and every packet leaving the
# pod's subnet, so any outbound call by Grafana shows up, even one that fails. A browser opens every page in
# the menu (browser/pw-menu.js), which also triggers the calls Grafana only makes for a page.
# Usage: e2e-airgap.sh [image, default docker.io/msiipt/grafana:13.4.1-fix] [idle seconds, default 90]
set -uo pipefail

IMAGE="${1:-docker.io/msiipt/grafana:13.4.1-fix}"
IDLE="${2:-90}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
mkdir -p "$SP"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
POD=gf-e2e
NET=gf-airgap
SUBNET=10.89.77.0/24
POD_IP=10.89.77.10
PORT=13000
BASE="http://127.0.0.1:${PORT}"
AUTH="admin:admin"
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
PLAYWRIGHT_CORE="${PLAYWRIGHT_CORE:-$SP/pw/node_modules/playwright-core}"
[ -d "$PLAYWRIGHT_CORE" ] || npm install --prefix "$SP/pw" --ignore-scripts --no-audit --no-fund --silent playwright-core
# id=signature. A plugin that build/plugins.sh rebuilt has lost its signature.
EXPECT=$(awk -F'\t' '!/^#/ && NF { print $1 ($4 == "-" ? "=valid" : "=unsigned") }' "$HERE/../plugins.tsv")

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
api() { curl -sS -u "$AUTH" -H 'Content-Type: application/json' "$@" 2>/dev/null; }
cleanup() { $P rm -f gf-airgap-relay >/dev/null 2>&1; $P pod rm -f "$POD" >/dev/null 2>&1; $P network rm -f "$NET" >/dev/null 2>&1; }

cleanup
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" --subnet "$SUBNET" "$NET" >/dev/null
$P pod create --name "$POD" --network "$NET" --ip "$POD_IP" >/dev/null || { echo "FAIL  pod create"; exit 1; }

# Loopback traffic (Grafana <-> Redis, Grafana <-> its plugins), traffic to the relay and link-local
# multicast from interfaces joining the bridge stay out of the capture; DNS queries and any unicast
# leaving the pod are kept.
$P run -d --pod "$POD" --name gf-e2e-sniff --cap-add NET_RAW --cap-add NET_ADMIN localhost/e2e-tools:latest \
  tcpdump -i any -nn -l '(udp port 53 or tcp port 53) or (ip and not net 127.0.0.0/8 and not dst net 224.0.0.0/4 and not (src net 10.89.77.0/24 and dst net 10.89.77.0/24)) or (ip6 and not ip6 host ::1 and not dst net ff00::/8)' \
  >/dev/null || { echo "FAIL  sniffer start"; cleanup; exit 1; }
sleep 3

# Control: the sidecar's own connection must fail, and its DNS lookup must show up in the capture.
# A connection to an external IP fails inside the kernel (no route) without sending a packet, so
# outbound calls are caught through the DNS lookups that precede them.
$P exec gf-e2e-sniff curl -sS -m 5 -o /dev/null http://1.1.1.1 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ]
check "pod has no internet route" $? "curl http://1.1.1.1 exit=$rc"
$P exec gf-e2e-sniff nslookup -timeout=2 -retry=1 capture-control.example >/dev/null 2>&1
sleep 2
cap=$($P logs gf-e2e-sniff 2>&1)
echo "$cap" | grep -q '? capture-control.example'
check "capture sees DNS queries (control)" $? "$(echo "$cap" | grep -c '? capture-control') control queries"
CAP_BASE=$(echo "$cap" | wc -l | tr -d ' ')

$P run -d --name gf-airgap-relay --network "$NET" --network podman -p "127.0.0.1:${PORT}:3000" localhost/e2e-tools:latest \
  socat TCP-LISTEN:3000,fork,reuseaddr "TCP:${POD_IP}:3000" >/dev/null || { echo "FAIL  relay start"; cleanup; exit 1; }
$P run -d --pod "$POD" --name gf-e2e-redis docker.io/library/redis:7-alpine >/dev/null 2>&1 || { echo "FAIL  redis start"; cleanup; exit 1; }
$P run -d --pod "$POD" --name gf-e2e-sentinel docker.io/library/redis:7-alpine sh -c \
  'printf "port 26379\nsentinel monitor mymaster 127.0.0.1 6379 1\nsentinel down-after-milliseconds mymaster 5000\n" > /tmp/sentinel.conf && exec redis-sentinel /tmp/sentinel.conf' \
  >/dev/null 2>&1 || { echo "FAIL  sentinel start"; cleanup; exit 1; }
START=$(date +%s)
$P run -d --pod "$POD" --name gf-e2e-grafana --platform linux/amd64 "$IMAGE" >/dev/null 2>&1 || { echo "FAIL  grafana start"; cleanup; exit 1; }

health=""
for i in $(seq 1 100); do
  health=$(curl -fsS --max-time 3 "$BASE/api/health" 2>/dev/null) && break
  [ "$($P inspect -f '{{.State.Status}}' gf-e2e-grafana 2>/dev/null)" != "running" ] && { echo "FAIL  grafana exited"; $P logs --tail 30 gf-e2e-grafana; cleanup; exit 1; }
  sleep 3
done
echo "$health" | jq -e '.database=="ok" and .version=="13.4.1"' >/dev/null 2>&1
check "health" $? "after $(( $(date +%s) - START ))s $(echo "$health" | jq -c . 2>/dev/null)"

user=$(api "$BASE/api/user")
echo "$user" | jq -e '.login=="admin"' >/dev/null 2>&1
check "admin login" $? "login=$(echo "$user" | jq -r .login 2>/dev/null)"

sleep 5
plugins=$(api "$BASE/api/plugins?embedded=0")
for spec in $EXPECT; do
  id="${spec%%=*}"; want="${spec#*=}"
  got=$(echo "$plugins" | jq -r --arg id "$id" '.[] | select(.id==$id) | .signature' 2>/dev/null)
  [ "$got" = "$want" ]
  check "plugin $id" $? "signature=${got:-NOT LOADED} (expected $want)"
done
ids_json=$(for spec in $EXPECT; do echo "${spec%%=*}"; done | jq -R . | jq -sc .)
extra=$(echo "$plugins" | jq -r --argjson ids "$ids_json" '[.[] | select(.id as $i | $ids | index($i) | not) | select(.signature != "internal") | .id] | join(",")' 2>/dev/null)
[ -z "$extra" ]
check "no plugins beyond the bundled $(echo "$ids_json" | jq length)" $? "${extra:-none}"
missing=""
for id in $(echo "$ids_json" | jq -r '.[]'); do
  c=$(curl -sS -o /dev/null -u "$AUTH" -w '%{http_code}' "$BASE/public/plugins/$id/module.js" 2>/dev/null)
  [ "$c" = "200" ] || missing="$missing $id=$c"
done
[ -z "$missing" ]
check "frontend module.js served for every plugin" $? "${missing:-all 200}"
for id in grafana-metricsdrilldown-app grafana-lokiexplore-app; do
  md=$(api "$BASE/api/plugins/$id/settings")
  echo "$md" | jq -e '.enabled==true' >/dev/null 2>&1
  check "$id enabled" $? "enabled=$(echo "$md" | jq -r .enabled 2>/dev/null)"
done
perrs=$(api "$BASE/api/plugins/errors")
[ "$(echo "$perrs" | jq 'length' 2>/dev/null)" = "0" ]
check "no plugin load errors" $? "$(echo "$perrs" | jq -c . 2>/dev/null | cut -c1-200)"

# shellcheck source=/dev/null
. "$HERE/e2e-checks.inc"

# Effective configuration, as Grafana sees it after env overrides.
s=$(api "$BASE/api/admin/settings")
bad=""
for kv in analytics.reporting_enabled=false analytics.check_for_updates=false analytics.check_for_plugin_updates=false \
  analytics.feedback_links_enabled=false news.news_feed_enabled=false security.disable_gravatar=true \
  snapshots.external_enabled=false cloud_migration.enabled=false plugins.preinstall_disabled=true \
  plugins.plugin_admin_enabled=false plugins.public_key_retrieval_disabled=true \
  grafana_net.url=http://127.0.0.1:1 grafana_com.url=http://127.0.0.1:1 grafana_com.api_url=http://127.0.0.1:1/api \
  database.wal=true database.query_retries=3 paths.plugins=/var/lib/grafana/plugins \
  help.enabled=false public_dashboards.enabled=false security.content_security_policy=true; do
  k="${kv%%=*}"; want="${kv#*=}"
  got=$(echo "$s" | jq -r --arg s "${k%%.*}" --arg k "${k#*.}" '.[$s][$k] // "MISSING"' 2>/dev/null)
  [ "$got" = "$want" ] || bad="$bad $k=$got"
done
[ -z "$bad" ]
check "image settings effective (20 keys)" $? "${bad:-all as expected}"

fs=$(api "$BASE/api/frontend/settings")
echo "$fs" | jq -e '.newsFeedEnabled==false and .pluginAdminEnabled==false and .feedbackLinksEnabled==false and .helpEnabled==false and .publicDashboardsEnabled==false and .cloudMigrationEnabled==false' >/dev/null 2>&1
check "frontend: news feed, plugin install UI, feedback links, help, shared dashboards, cloud migration off" $? "$(echo "$fs" | jq -c '{newsFeedEnabled,pluginAdminEnabled,feedbackLinksEnabled,helpEnabled,publicDashboardsEnabled,cloudMigrationEnabled}' 2>/dev/null)"
csp=$(curl -sS -D - -o /dev/null "$BASE/login" 2>/dev/null | grep -i '^content-security-policy:' | tr -d '\r')
echo "$csp" | grep -q "'nonce-" && echo "$csp" | grep -q "img-src 'self' data: blob:;" && echo "$csp" | grep -q "connect-src 'self' ws://" && ! echo "$csp" | grep -qE 'grafana\.com|cartocdn|\$'
check "CSP header: nonce set, no external hosts, no unexpanded variables" $? "$(echo "$csp" | cut -c1-140)..."
nav=$(curl -sS -u "$AUTH" "$BASE/" 2>/dev/null)
echo "$nav" | grep -q '"id":"home"' && ! echo "$nav" | grep -qE '"id":"(migrate-to-cloud|help)"'
check "nav menu: no help menu, no Migrate to Grafana Cloud" $? ""

# On-demand paths that have no switch of their own must fail at once, not wait on the network.
g=$(curl -sS -o /dev/null -u "$AUTH" -w '%{http_code} %{time_total}' "$BASE/api/gnet/plugins" 2>/dev/null)
code="${g%% *}"; tt="${g#* }"
[ "$code" != "200" ] && awk -v t="$tt" 'BEGIN{exit !(t<3)}'
check "plugin catalog proxy fails fast" $? "HTTP=$code ${tt}s"
a=$(curl -sS -o /dev/null -u "$AUTH" -w '%{http_code} %{content_type} %{time_total}' "$BASE/avatar/46d229b033af06a191ff2267bca9ae56" 2>/dev/null)
echo "$a" | grep -q '^200 image/'
check "avatar served locally" $? "$a"

(cd "$HERE/browser" && node pw-menu.js "$PLAYWRIGHT_CORE" "$BASE") 2>&1 | tee "$SP/e2e-airgap-menu.log"
pass=$((pass + $(grep -c '^PASS' "$SP/e2e-airgap-menu.log"))); fail=$((fail + $(grep -c '^FAIL' "$SP/e2e-airgap-menu.log")))
grep -qE '^(PASS|FAIL)' "$SP/e2e-airgap-menu.log" || { echo "FAIL  browser run"; fail=$((fail+1)); }

# Background jobs run after startup; give them time before reading the capture.
echo "INFO  idling ${IDLE}s for background jobs"
sleep "$IDLE"
observed=$(( $(date +%s) - START ))
cap=$($P logs gf-e2e-sniff 2>&1 | tail -n +"$((CAP_BASE + 1))")
$P logs gf-e2e-sniff > "$SP/e2e-airgap-capture-$(echo "$IMAGE" | tr '/:' '__').txt" 2>&1
n=$(echo -n "$cap" | grep -c .)
[ "$n" -eq 0 ]
check "no outbound DNS or connection attempt from the pod (${observed}s observed)" $? "packets=$n"
if [ "$n" -gt 0 ]; then
  echo "$cap" | grep -oE '[A-Z]+\? [^ ]+' | sort | uniq -c | sed 's/^/  DNS /'
  echo "$cap" | grep -E 'Flags \[S\]' | grep -oE '> [0-9a-f.:]+' | sort | uniq -c | sed 's/^/  SYN /'
  echo "$cap" | head -12 | cut -c1-200 | sed 's/^/  RAW /'
fi

$P logs gf-e2e-grafana 2>&1 | grep -q 'directory does not exist'
[ $? -ne 0 ]
check "plugins path exists" $? ""
$P logs gf-e2e-grafana 2>&1 | grep -q 'Core plugin expected to be loaded as external'
[ $? -ne 0 ]
check "canvas loaded (no missing-external error)" $? ""
errors=$($P logs gf-e2e-grafana 2>&1 | grep -E 'level=(error|crit)')
echo "INFO  error-level log lines: $(echo -n "$errors" | grep -c . )"
[ -n "$errors" ] && echo "$errors" | sed -E 's/^logger=([^ ]+) t=[^ ]+ level=([a-z]+) /  [\2] \1 /' | cut -c1-230 | head -15
$P logs gf-e2e-grafana > "$SP/e2e-airgap-grafana-$(echo "$IMAGE" | tr '/:' '__').log" 2>&1

cleanup
echo "RESULT  pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
