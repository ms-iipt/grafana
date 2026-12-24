#!/usr/bin/env bash
# Runs Grafana's own Playwright suites (e2e-playwright/ in this source tree) against the image, to check the
# features Grafana itself ships: dashboards, built-in panels, Explore, alerting, navigation. The image runs
# with its own settings on a network with no internet; only the suites' data source, dashboards and alert
# rule (devenv/) are added.
# The browser opens http://grafana.e2e, as users open http://<server>: without HTTPS browsers leave out some
# functions (crypto.randomUUID, the clipboard), which they do offer on localhost, where upstream tests.
# Usage: e2e-official.sh [image, default docker.io/msiipt/grafana:13.4.1-fix] [suite ...]
#   Suites are project names from playwright.config.ts. Default: smoke dashboards panels alerting various
#   ENVS="GF_X=1 GF_Y=2" passes extra settings to Grafana, OUT= sets the result directory,
#     ENVS="GF_ENVIRONMENT_STACK_ID=12345 GF_PUBLIC_DASHBOARDS_ENABLED=true" are the settings of upstream's own
#     test server (scripts/grafana-server/custom.ini); the restore, table and shared dashboard tests need them
#   GREP= runs only the tests whose title matches, KEEP=1 leaves Grafana running on http://127.0.0.1:13300,
#   SITE=127.0.0.1 opens Grafana on localhost, as upstream does
# Needs node, npm and access to registry.npmjs.org (first run only).
set -uo pipefail
IMAGE="${1:-docker.io/msiipt/grafana:13.4.1-fix}"; [ $# -gt 0 ] && shift
SUITES=("$@"); [ ${#SUITES[@]} -gt 0 ] || SUITES=(smoke dashboards panels alerting various)
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}/official"
OUT="${OUT:-$SP/results}"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
NET=gf-official
SUBNET=10.89.81.0/24
GF_IP=10.89.81.10
PORT=13300
BASE="http://127.0.0.1:${PORT}"
export GRAFANA_URL="http://${SITE:-grafana.e2e}:${PORT}"
export PW_EXE="${PW_EXE:-$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium-*/chrome-mac-arm64/*.app/Contents/MacOS/* 2>/dev/null | tail -1)}"

# The suites import from the source tree, so they run in a copy of the parts they need: node_modules in the
# repository itself would get in the way of the image build.
SRC="$SP/src"
rm -rf "$SRC/e2e-playwright" "$SRC/devenv" "$SRC/public"; mkdir -p "$SRC" "$OUT"
(cd "$ROOT" && git ls-files -z e2e-playwright devenv/dev-dashboards devenv/datasources.yaml devenv/dashboards.yaml \
  devenv/alert_rules.yaml playwright.config.ts public/app/features/dashboard/components/PanelEditor \
  public/app/features/dashboard/services | tar --null -T - -cf -) | tar -xf - -C "$SRC"
cp "$HERE/official.config.ts" "$SRC/"
echo '{"compilerOptions":{"module":"ESNext","moduleResolution":"bundler","jsx":"react-jsx","esModuleInterop":true,"skipLibCheck":true}}' > "$SRC/tsconfig.json"
if [ ! -d "$SRC/node_modules/@grafana/plugin-e2e" ]; then
  # Versions from package.json and pnpm-lock.yaml of this release, except Playwright: 1.66.1 matches the
  # Chromium build the other browser tests use. The override is pnpm-workspace.yaml's: plugin-e2e brings the
  # selectors of an older Grafana.
  echo '{"private":true,"overrides":{"@grafana/e2e-selectors":"13.4.1"}}' > "$SRC/package.json"
  npm install --prefix "$SRC" --ignore-scripts --no-audit --no-fund --silent --legacy-peer-deps \
    @playwright/test@1.66.1 @grafana/plugin-e2e@3.12.0 @grafana/e2e-selectors@13.4.1 @grafana/data@13.4.1 \
    @axe-core/playwright@4.11.1 axe-core@4.11.1 prom-client@15.1.3 lodash@4 date-fns@4.4.0 || exit 1
fi

cleanup() {
  $P rm -f -v gfo-relay gfo-grafana >/dev/null 2>&1
  $P network rm -f "$NET" >/dev/null 2>&1
}
cleanup
# A bridge name of its own: podman keeps "forwarding = 0" for the interface of an internal network, and a later
# network that gets the same podmanN name would then be unreachable from the host.
$P network create --internal --interface-name "$NET" --subnet "$SUBNET" "$NET" >/dev/null
PROV="$SP/provisioning"; rm -rf "$PROV"; mkdir -p "$PROV"/{datasources,dashboards,alerting,plugins}
cp "$SRC/devenv/datasources.yaml" "$PROV/datasources/"
cp "$SRC/devenv/dashboards.yaml" "$PROV/dashboards/"
cp "$SRC/devenv/alert_rules.yaml" "$PROV/alerting/"
# All tests share the session of one login. Grafana replaces its token every 10 minutes, which would log out
# every test that starts later with the saved one.
env_args=(-e GF_AUTH_TOKEN_ROTATION_INTERVAL_MINUTES=1440); for e in ${ENVS:-}; do env_args+=(-e "$e"); done
$P run -d --name gfo-grafana --network "$NET" --ip "$GF_IP" --platform "${PLATFORM:-linux/amd64}" "${env_args[@]}" \
  -v "$PROV:/etc/grafana/provisioning:ro" -v "$SRC/devenv/dev-dashboards:/usr/share/grafana/devenv/dev-dashboards:ro" \
  "$IMAGE" >/dev/null || { echo "FAIL  start gfo-grafana"; cleanup; exit 1; }
$P run -d --name gfo-relay --network "$NET" --network podman -p "127.0.0.1:${PORT}:3000" localhost/e2e-tools:latest \
  socat TCP-LISTEN:3000,fork,reuseaddr "TCP:${GF_IP}:3000" >/dev/null || { echo "FAIL  start gfo-relay"; cleanup; exit 1; }
up=""; for i in $(seq 1 100); do up=$(curl -fsS --max-time 3 "$BASE/api/health" 2>/dev/null) && break; sleep 3; done
[ -n "$up" ] || { echo "FAIL  Grafana did not start"; $P logs --tail 30 gfo-grafana; cleanup; exit 1; }
echo "== $IMAGE $(echo "$up" | jq -c '{version,commit}')"
# Dashboards are provisioned in the background.
for i in $(seq 1 60); do
  n=$(curl -fsS -u admin:admin "$BASE/api/search?type=dash-db&limit=1000" 2>/dev/null | jq length)
  [ "${n:-0}" -ge 150 ] && break; sleep 2
done
echo "INFO  provisioned dashboards: ${n:-0}"

args=(); for s in "${SUITES[@]}"; do args+=(--project "$s"); done
[ -n "${GREP:-}" ] && args+=(--grep "$GREP")
(cd "$SRC" && RESULTS="$OUT" npx --no-install playwright test -c official.config.ts "${args[@]}") > "$OUT/run.log" 2>&1
rc=$?
$P logs gfo-grafana > "$OUT/grafana.log" 2>&1
jq -r '
  def specs: (.specs[]?), (.suites[]? | specs);
  .suites[] | .file as $f | specs | . as $s | .tests[]
  | [.status, .projectName, ($s.file // $f), $s.title, ([.results[-1].errors[]?.message] | first // "" | gsub("\u001b\\[[0-9;]*m"; "") | gsub("\\s+"; " ") | .[0:300])] | @tsv
' "$OUT/results.json" > "$OUT/tests.tsv"
awk -F'\t' '{ n[$1]++ } END { printf "RESULT  passed=%d flaky=%d failed=%d skipped=%d\n", n["expected"], n["flaky"], n["unexpected"], n["skipped"] }' "$OUT/tests.tsv"
awk -F'\t' '$1 == "unexpected" { printf "FAIL  [%s] %s: %s\n      %s\n", $2, $3, $4, $5 }' "$OUT/tests.tsv"
[ -n "${KEEP:-}" ] && { echo "INFO  Grafana kept at $BASE"; exit "$rc"; }
cleanup
exit "$rc"
