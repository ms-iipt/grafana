#!/usr/bin/env bash
# Runs the real migration with `podman compose` (docker-compose provider here): the user's 12.2.9
# compose file on a fresh volume, backup with podman volume export, the new compose file on the same
# volume, a headless-browser CSP check, then the documented rollback from the backup.
# Usage: e2e-compose.sh [new compose file, default ../deploy/docker-compose.yml]
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
mkdir -p "$SP"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
NEWC="${1:-$HERE/../deploy/docker-compose.yml}"
OLDC="$HERE/fixtures/compose-12.2.9.yml"
DIR="$SP/compose/grafana"   # directory named grafana → compose project grafana → volume grafana_grafana-data
VOL=grafana_grafana-data
BASE="http://127.0.0.1:18080"
AUTH="admin:admin"
BACKUP="$SP/compose/grafana-data-12.2.9.tar"
SHOTS="$SP/compose/shots"
export DOCKER_DEFAULT_PLATFORM=linux/amd64
# Any recent Chromium works; unset, Playwright looks for its own download.
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/chrome-headless-shell-mac-arm64/chrome-headless-shell 2>/dev/null | tail -1)}"
PLAYWRIGHT_CORE="${PLAYWRIGHT_CORE:-$SP/pw/node_modules/playwright-core}"
[ -d "$PLAYWRIGHT_CORE" ] || npm install --prefix "$SP/pw" --ignore-scripts --no-audit --no-fund --silent playwright-core

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then echo "PASS  $1  $3"; pass=$((pass+1)); else echo "FAIL  $1  $3"; fail=$((fail+1)); fi; }
api() { curl -sS -u "$AUTH" -H 'Content-Type: application/json' "$@" 2>/dev/null; }
compose() { (cd "$DIR" && $P compose -f docker-compose.yml -f "$HERE/fixtures/compose-loopback.yml" "$@" 2>&1 | grep -v 'Executing external compose provider\|podman-compose(1)\|^$' | sed 's/^/  compose: /' | tail -4); }
wait_healthy() {
  for i in $(seq 1 150); do
    h=$(curl -fsS --max-time 3 "$BASE/api/health" 2>/dev/null) && { echo "$h"; return 0; }
    sleep 3
  done
  # stderr: the caller captures stdout, which would swallow the log.
  $P logs --tail 30 grafana 2>&1 | sed 's/^/  LOG /' >&2; return 1
}

# The container and the volume have the same names as on the real server, and this test deletes both.
if [ -z "${FORCE:-}" ] && { $P container exists grafana || $P volume exists "$VOL"; }; then
  echo "A container named grafana or a volume named $VOL exists here, and this test would delete it." >&2
  echo "Never run it on the server. If they are left over from an earlier test run, set FORCE=1." >&2
  exit 2
fi
$P rm -f grafana >/dev/null 2>&1; $P network rm -f grafana_default >/dev/null 2>&1; $P volume rm -f "$VOL" >/dev/null 2>&1
rm -rf "$DIR" "$SHOTS" "$BACKUP"; mkdir -p "$DIR" "$SHOTS"

echo "== phase 1: the user's 12.2.9 compose file on a fresh volume"
cp "$OLDC" "$DIR/docker-compose.yml"
compose up -d
h=$(wait_healthy); check "old: podman compose up with the 12.2.9 file" $? "$(echo "$h" | jq -c '{version,database}' 2>/dev/null)"
api -X POST "$BASE/api/folders" -d '{"uid":"e2e-folder","title":"E2E Folder"}' >/dev/null
ds() { api -X POST "$BASE/api/datasources" -d "$1" >/dev/null; }
ds '{"name":"e2e-testdata","type":"grafana-testdata-datasource","access":"proxy","uid":"e2e-testdata"}'
ds '{"name":"e2e-prom","type":"prometheus","access":"proxy","url":"http://prom.internal:9090","uid":"e2e-prom"}'
ds '{"name":"e2e-pg","type":"grafana-postgresql-datasource","access":"proxy","url":"pg.internal:5432","user":"e2e","uid":"e2e-pg","jsonData":{"database":"e2e","sslmode":"disable"},"secureJsonData":{"password":"e2e-secret"}}'
ds '{"name":"e2e-influx","type":"influxdb","access":"proxy","url":"http://influx.internal:8086","uid":"e2e-influx","jsonData":{"dbName":"e2e"}}'
ds '{"name":"e2e-es","type":"elasticsearch","access":"proxy","url":"http://es.internal:9200","uid":"e2e-es","jsonData":{"index":"e2e","timeField":"@timestamp"}}'
DS_OLD=$(api "$BASE/api/datasources" | jq -r '[.[].type] | sort | join(",")')
default_ds() { api "$BASE/api/datasources" | jq -r '.[] | select(.isDefault) | .name'; }
DEFAULT_OLD=$(default_ds)
api -X POST "$BASE/api/library-elements" -d '{"uid":"e2e-lib","folderUid":"e2e-folder","name":"e2e-lib","kind":1,"model":{"type":"stat","title":"library stat","datasource":{"type":"grafana-testdata-datasource","uid":"e2e-testdata"}}}' >/dev/null
TD='{"type":"grafana-testdata-datasource","uid":"e2e-testdata"}'
DASH='{"uid":"e2e-dash","title":"E2E Dashboard","tags":["e2e"],"schemaVersion":41,
 "templating":{"list":[{"type":"custom","name":"srv","query":"a,b,c","current":{"text":"a","value":"a"}}]},
 "panels":[
  {"id":1,"type":"timeseries","title":"ts","gridPos":{"x":0,"y":0,"w":12,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":2,"type":"stat","title":"stat","gridPos":{"x":12,"y":0,"w":6,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":3,"type":"table","title":"table","gridPos":{"x":18,"y":0,"w":6,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk_table"}]},
  {"id":4,"type":"gauge","title":"gauge","gridPos":{"x":0,"y":8,"w":6,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":5,"type":"piechart","title":"pie","gridPos":{"x":6,"y":8,"w":6,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":6,"type":"canvas","title":"canvas","gridPos":{"x":12,"y":8,"w":6,"h":8}},
  {"id":7,"type":"state-timeline","title":"state","gridPos":{"x":18,"y":8,"w":6,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":8,"type":"text","title":"text","gridPos":{"x":0,"y":16,"w":12,"h":4},"options":{"content":"hello"}},
  {"id":9,"title":"library stat","gridPos":{"x":12,"y":16,"w":12,"h":4},"libraryPanel":{"uid":"e2e-lib","name":"e2e-lib"}}
 ]}'
api -X POST "$BASE/api/dashboards/db" -d "{\"dashboard\":$DASH,\"folderUid\":\"e2e-folder\",\"overwrite\":true,\"message\":\"v1\"}" >/dev/null
DASH2=$(echo "$DASH" | jq -c '.description="second version"')
api -X POST "$BASE/api/dashboards/db" -d "{\"dashboard\":$DASH2,\"folderUid\":\"e2e-folder\",\"overwrite\":true,\"message\":\"v2\"}" >/dev/null
RULE='{"uid":"e2e-rule","title":"e2e-rule","ruleGroup":"e2e-group","folderUID":"e2e-folder","orgID":1,"for":"1m","noDataState":"OK","execErrState":"Error","condition":"B",
 "data":[{"refId":"A","relativeTimeRange":{"from":600,"to":0},"datasourceUid":"e2e-testdata","model":{"refId":"A","scenarioId":"random_walk"}},
  {"refId":"R","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__","model":{"refId":"R","type":"reduce","expression":"A","reducer":"last"}},
  {"refId":"B","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__","model":{"refId":"B","type":"threshold","expression":"R","conditions":[{"evaluator":{"type":"gt","params":[100000]}}]}}]}'
api -X POST -H 'X-Disable-Provenance: true' "$BASE/api/v1/provisioning/alert-rules" -d "$RULE" >/dev/null
api -X POST -H 'X-Disable-Provenance: true' "$BASE/api/v1/provisioning/contact-points" -d '{"uid":"e2e-email","name":"e2e-email","type":"email","settings":{"addresses":"ops@example.invalid"}}' >/dev/null
api -X POST "$BASE/api/admin/users" -d '{"name":"viewer","login":"viewer","email":"viewer@example.invalid","password":"viewer-pass-123"}' >/dev/null
TEAM=$(api -X POST "$BASE/api/teams" -d '{"name":"e2e-team"}' | jq -r .teamId)
VID=$(api "$BASE/api/users/lookup?loginOrEmail=viewer" | jq -r .id)
api -X POST "$BASE/api/teams/$TEAM/members" -d "{\"userId\":$VID}" >/dev/null
SA=$(api -X POST "$BASE/api/serviceaccounts" -d '{"name":"e2e-sa","role":"Viewer"}' | jq -r .id)
TOKEN=$(api -X POST "$BASE/api/serviceaccounts/$SA/tokens" -d '{"name":"e2e-token"}' | jq -r .key)
api -X POST "$BASE/api/playlists" -d '{"name":"e2e-pl","interval":"5m","items":[{"type":"dashboard_by_uid","value":"e2e-dash"}]}' >/dev/null
api -X POST "$BASE/api/annotations" -d '{"text":"e2e-annotation","tags":["e2e"]}' >/dev/null
api -X PUT "$BASE/api/org/preferences" -d '{"homeDashboardUID":"e2e-dash"}' >/dev/null
PANELS_OLD=$(api "$BASE/api/dashboards/uid/e2e-dash" | jq -c '[.dashboard.panels[] | (.type // "library")]')
VERS_OLD=$(api "$BASE/api/dashboards/uid/e2e-dash/versions" | jq 'if type=="array" then length else (.versions // [] | length) end')
RULES_OLD=$(api "$BASE/api/v1/provisioning/alert-rules" | jq -r '[.[].title] | join(",")')
dashboards() { api "$BASE/api/search?type=dash-db&limit=1000" | jq -r '.[] | "\(.folderTitle)/\(.title)"' | sort; }
BOARDS_OLD=$(dashboards)
[ -n "$TOKEN" ] && [ "$TOKEN" != "null" ] && [ -n "$RULES_OLD" ] && [ "$VERS_OLD" -ge 2 ]
check "old: content created" $? "datasources=[$DS_OLD] versions=$VERS_OLD rules=[$RULES_OLD]"
sleep 15

echo "== upgrade: down, backup, swap the file, up"
compose down
$P volume export "$VOL" -o "$BACKUP"; [ -s "$BACKUP" ]; check "backup: podman volume export" $? "$(du -h "$BACKUP" | cut -f1)"
cp "$NEWC" "$DIR/docker-compose.yml"
START=$(date +%s)
compose up -d
h=$(wait_healthy); check "new: podman compose up with the new file" $? "after $(( $(date +%s) - START ))s $(echo "$h" | jq -c '{version,database}' 2>/dev/null)"
m=$($P inspect grafana --format '{{range .Mounts}}{{.Name}}:{{.Destination}} {{end}}' 2>/dev/null)
echo "$m" | grep -q "^$VOL:/var/lib/grafana"; check "new: same volume mounted" $? "$m"
ce=$($P inspect grafana --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null | grep -c '^GF_SECURITY_ADMIN\|^GF_HELP\|^GF_PUBLIC')
echo "INFO  GF_ env in container: $($P inspect grafana --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -c '^GF_') (all from the image)"
sleep 10
api "$BASE/api/user" | jq -e '.login=="admin"' >/dev/null 2>&1; check "new: admin login (same password)" $? ""
f=$(api "$BASE/api/folders/e2e-folder" | jq -r .title); [ "$f" = "E2E Folder" ]; check "new: folder" $? "$f"
d=$(api "$BASE/api/dashboards/uid/e2e-dash")
PANELS_NEW=$(echo "$d" | jq -c '[.dashboard.panels[] | (.type // "library")]' 2>/dev/null)
[ "$PANELS_NEW" = "$PANELS_OLD" ] && [ "$(echo "$d" | jq -r .meta.folderUid)" = "e2e-folder" ]
check "new: dashboard, panels and folder intact" $? "panels=$PANELS_NEW"
boards=$(dashboards); added=$(comm -13 <(echo "$BOARDS_OLD") <(echo "$boards") | paste -sd'|' -); gone=$(comm -23 <(echo "$BOARDS_OLD") <(echo "$boards") | paste -sd'|' -)
[ -n "$BOARDS_OLD" ] && [ -z "$gone" ] && [ "$added" = "$(printf '기본 대시보드/%s\n' 'JSON 데이터 조회' 'PostgreSQL 모니터링' 'Redis 모니터링' '서버 모니터링' | sort | paste -sd'|' -)" ]
check "new: existing dashboards stay, the image's four are added" $? "kept=[$(echo "$BOARDS_OLD" | paste -sd'|' -)] added=[$added] gone=[$gone]"
VERS_NEW=$(api "$BASE/api/dashboards/uid/e2e-dash/versions" | jq 'if type=="array" then length else (.versions // [] | length) end' 2>/dev/null)
[ "${VERS_NEW:-0}" -ge "$VERS_OLD" ]; check "new: dashboard version history" $? "old=$VERS_OLD new=$VERS_NEW"
l=$(api "$BASE/api/library-elements/e2e-lib" | jq -r '.result.name // empty'); [ "$l" = "e2e-lib" ]; check "new: library panel" $? "$l"
DS_NEW=$(api "$BASE/api/datasources" | jq -r '[.[].type] | sort | join(",")'); [ "$DS_NEW" = "$(echo "$DS_OLD,redis-datasource" | tr , '\n' | sort | paste -sd, -)" ]; check "new: datasources kept, plus the image's Redis" $? "$DS_NEW"
d=$(default_ds); [ -n "$DEFAULT_OLD" ] && [ "$d" = "$DEFAULT_OLD" ]; check "new: the default datasource is still the same" $? "$d"
pg=$(api "$BASE/api/datasources/uid/e2e-pg/health" | jq -r .message 2>/dev/null)
echo "$pg" | grep -qiv 'decrypt\|secret'; check "new: datasource secret still decrypts (postgres reaches the network step)" $? "$pg"
RULES_NEW=$(api "$BASE/api/v1/provisioning/alert-rules" | jq -r '[.[].title] | join(",")'); [ "$RULES_NEW" = "$RULES_OLD" ]; check "new: alert rule" $? "$RULES_NEW"
api "$BASE/api/v1/provisioning/contact-points" | jq -e 'map(.name) | index("e2e-email") != null' >/dev/null 2>&1; check "new: contact point" $? ""
api "$BASE/api/teams/search?name=e2e-team" | jq -e '.totalCount==1' >/dev/null 2>&1; check "new: user and team" $? ""
tc=$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$BASE/api/search" 2>/dev/null); [ "$tc" = "200" ]; check "new: service account token" $? "HTTP=$tc"
api "$BASE/api/playlists" | jq -e 'map(.name) | index("e2e-pl") != null' >/dev/null 2>&1; check "new: playlist" $? ""
api "$BASE/api/annotations?tags=e2e" | jq -e 'length>=1' >/dev/null 2>&1; check "new: annotation" $? ""
api "$BASE/api/org/preferences" | jq -e '.homeDashboardUID=="e2e-dash"' >/dev/null 2>&1; check "new: home dashboard preference" $? ""

# id:signature. A plugin that build/plugins.sh rebuilt has lost its signature.
EXPECT=$(awk -F'\t' '!/^#/ && NF { print $1 ($4 == "-" ? ":valid" : ":unsigned") }' "$HERE/../plugins.tsv"); n=$(echo "$EXPECT" | wc -l | tr -d ' ')
pl=$(api "$BASE/api/plugins"); bad=""
for e in $EXPECT; do got=$(echo "$pl" | jq -r --arg id "${e%%:*}" '.[] | select(.id==$id) | .signature'); [ "$got" = "${e#*:}" ] || bad="$bad ${e%%:*}=${got:-missing}"; done
[ -z "$bad" ]; check "new: all $n bundled plugins load from the image" $? "${bad:-$n/$n with expected signatures}"
pe=$(api "$BASE/api/plugins/errors"); [ "$(echo "$pe" | jq 'length' 2>/dev/null)" = "0" ]; check "new: no plugin errors" $? "$(echo "$pe" | jq -c . | cut -c1-120)"

s=$(api "$BASE/api/admin/settings"); bad=""
for kv in plugins.preinstall_disabled=true analytics.reporting_enabled=false analytics.check_for_updates=false news.news_feed_enabled=false \
  paths.plugins=/var/lib/grafana/plugins help.enabled=false public_dashboards.enabled=false security.content_security_policy=true \
  cloud_migration.enabled=false database.wal=true; do
  k="${kv%%=*}"; want="${kv#*=}"; got=$(echo "$s" | jq -r --arg s "${k%%.*}" --arg k "${k#*.}" '.[$s][$k] // "MISSING"')
  [ "$got" = "$want" ] || bad="$bad $k=$got"
done
[ -z "$bad" ]; check "new: image settings in effect with no compose environment" $? "${bad:-10/10}"
csp=$(curl -sS -D - -o /dev/null "$BASE/login" 2>/dev/null | grep -i '^content-security-policy:' | tr -d '\r')
echo "$csp" | grep -q "'nonce-" && echo "$csp" | grep -q "img-src 'self' data: blob:;" && ! echo "$csp" | grep -qE 'grafana\.com|cartocdn|\$'
check "new: CSP header (nonce, no external hosts, no unexpanded variables)" $? ""

# A dashboard with every newly bundled panel, plus Geomap, whose internet tiles the CSP is expected to block.
PD='{"uid":"e2e-plugins","title":"E2E Plugins","schemaVersion":41,
 "templating":{"list":[{"type":"custom","name":"srv","query":"a,b,c","current":{"text":"a","value":"a"}}]},
 "panels":[
  {"id":1,"type":"vonage-status-panel","title":"status","gridPos":{"x":0,"y":0,"w":6,"h":6},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":2,"type":"marcusolsson-dynamictext-panel","title":"dynamic text","gridPos":{"x":6,"y":0,"w":6,"h":6},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":3,"type":"volkovlabs-echarts-panel","title":"echarts","gridPos":{"x":12,"y":0,"w":12,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":4,"type":"volkovlabs-variable-panel","title":"variable","gridPos":{"x":0,"y":6,"w":6,"h":6},"options":{"variable":"srv"}},
  {"id":6,"type":"andrewbmchugh-flow-panel","title":"flow","gridPos":{"x":0,"y":12,"w":6,"h":6},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]},
  {"id":7,"type":"grafana-clock-panel","title":"clock","gridPos":{"x":6,"y":12,"w":6,"h":6}},
  {"id":8,"type":"marcusolsson-treemap-panel","title":"treemap","gridPos":{"x":12,"y":8,"w":12,"h":8},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk_table"}]},
  {"id":9,"type":"canvas","title":"canvas","gridPos":{"x":12,"y":16,"w":6,"h":6}},
  {"id":10,"type":"geomap","title":"geomap","gridPos":{"x":18,"y":16,"w":6,"h":6}},
  {"id":11,"type":"timeseries","title":"timeseries","gridPos":{"x":0,"y":18,"w":12,"h":5},"datasource":'"$TD"',"targets":[{"refId":"A","scenarioId":"random_walk"}]}
 ]}'
api -X POST "$BASE/api/dashboards/db" -d "{\"dashboard\":$PD,\"overwrite\":true}" | jq -e '.status=="success"' >/dev/null 2>&1; check "new: plugin dashboard saved" $? ""

echo "== browser: CSP violations, page errors, plugin load failures"
pw=$(cd "$HERE/browser" && node pw-csp.js "$PLAYWRIGHT_CORE" "$BASE" "$SHOTS" 2>&1 | tail -1)
echo "$pw" > "$SP/compose/browser.json"
if echo "$pw" | jq -e 'type=="array"' >/dev/null 2>&1; then
  echo "$pw" | jq -r '.[] | "  \(.name) HTTP=\(.status) url=\(.url) csp=\(.csp|length) consoleCsp=\(.consoleCsp|length) pluginErrors=\(.pluginErrors|length) pageErrors=\(.pageErrors|length)"'
  echo "$pw" | jq -r '[.[].csp[] | "\(.directive) \(.blocked)"] | group_by(.) | map("  CSP \(length)x \(.[0])") | .[]'
  # Two blocks are the CSP doing its job: Geomap's map tiles, and the example files on GitHub that a Flow
  # panel loads until it is given its own SVG and YAML.
  unexpected=$(echo "$pw" | jq '[.[].csp[] | select((.blocked|test("cartocdn|arcgisonline|openstreetmap|raw\\.githubusercontent\\.com"))|not)] | length')
  [ "$unexpected" = "0" ]; check "browser: CSP blocks nothing but map tiles and Flow's GitHub examples" $? "unexpected=$unexpected"
  o=$(echo "$pw" | jq -r '[.[].outside[]] | unique | join(" ")'); [ -z "$o" ]; check "browser: no request to another host" $? "$(echo "$o" | cut -c1-300)"
  pe=$(echo "$pw" | jq '[.[].pluginErrors[]] | length'); [ "$pe" = "0" ]; check "browser: every panel plugin loads" $? "$(echo "$pw" | jq -c '[.[].pluginErrors[]]' | cut -c1-200)"
  echo "$pw" | jq -r '.[] | select((.pageErrors|length)>0) | "  pageErrors \(.name): \(.pageErrors|join(" | ")|.[0:300])"'
  echo "$pw" | jq -r '[.[].consoleCsp[]] | unique | .[0:6][] | "  consoleCsp: \(.[0:220])"'
else
  check "browser run" 1 "$(echo "$pw" | cut -c1-300)"
fi

echo "== password reset with the grafana binary (no shell in the image)"
r=$($P exec grafana grafana cli admin reset-admin-password 'Reset-pass-123' 2>&1 | tail -2 | tr '\n' ' ')
c=$(curl -sS -o /dev/null -w '%{http_code}' -u 'admin:Reset-pass-123' "$BASE/api/user")
[ "$c" = "200" ]; check "new: podman exec grafana grafana cli admin reset-admin-password" $? "HTTP=$c $(echo "$r" | cut -c1-160)"
if [ "$c" != "200" ]; then
  r2=$($P exec grafana grafana cli --homepath /usr/share/grafana --config /etc/grafana/grafana.ini admin reset-admin-password 'Reset-pass-123' 2>&1 | tail -2 | tr '\n' ' ')
  c2=$(curl -sS -o /dev/null -w '%{http_code}' -u 'admin:Reset-pass-123' "$BASE/api/user")
  echo "INFO  with --homepath/--config: HTTP=$c2 $(echo "$r2" | cut -c1-160)"
fi

$P logs grafana > "$SP/compose/grafana-new.log" 2>&1
grep -q 'plugins.dedupe' "$SP/compose/grafana-new.log"; [ $? -ne 0 ]; check "new: no duplicate plugin skipped" $? ""
echo "INFO  error-level log lines: $(grep -cE 'level=(error|crit)' "$SP/compose/grafana-new.log")"
grep -E 'level=(error|crit)' "$SP/compose/grafana-new.log" | sed -E 's/^logger=([^ ]+) t=[^ ]+ level=([a-z]+) /  [\2] \1 /' | cut -c1-220 | sort | uniq -c | sort -rn | head -10
compose down
rm -rf "$SP/compose/after"; mkdir -p "$SP/compose/after"
$P volume export "$VOL" -o "$SP/compose/after.tar" && tar -xf "$SP/compose/after.tar" -C "$SP/compose/after" 2>/dev/null
jm=$("${SQLITE3:-sqlite3}" "$(find "$SP/compose/after" -name grafana.db | head -1)" 'PRAGMA journal_mode;' 2>&1); [ "$jm" = "wal" ]; check "new: SQLite journal mode is WAL" $? "$jm"
pls=$(find "$SP/compose/after" -path '*plugins/*' -maxdepth 3 | wc -l | tr -d ' '); echo "INFO  entries in the volume's plugins/: $pls"

echo "== rollback: restore the backup and the 12.2.9 file"
$P volume rm "$VOL" >/dev/null && $P volume create "$VOL" >/dev/null && $P volume import "$VOL" "$BACKUP"
check "rollback: volume removed, recreated, imported" $? ""
cp "$OLDC" "$DIR/docker-compose.yml"
compose up -d
h=$(wait_healthy); echo "$h" | jq -e '.version=="12.2.9"' >/dev/null 2>&1; check "rollback: 12.2.9 up on the restored data" $? "$(echo "$h" | jq -c '{version,database}' 2>/dev/null)"
api "$BASE/api/dashboards/uid/e2e-dash" | jq -e '.dashboard.title=="E2E Dashboard"' >/dev/null 2>&1; check "rollback: dashboard and admin password from the backup" $? ""
api "$BASE/api/v1/provisioning/alert-rules" | jq -e 'map(.title) | index("e2e-rule") != null' >/dev/null 2>&1; check "rollback: alert rule" $? ""
compose down
$P volume rm -f "$VOL" >/dev/null 2>&1
echo "RESULT  pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
