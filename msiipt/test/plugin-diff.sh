#!/usr/bin/env bash
# Compares the plugins (type, id) two images load with no network at all and preinstall off, such as
# the running version and a new build. Plugins only the old image has are the ones an upgrade loses.
# Usage: plugin-diff.sh [old image] [new image]
OLD="${1:-docker.io/grafana/grafana:12.2.9}"
NEW="${2:-docker.io/msiipt/grafana:13.4.1-fix}"
SP="${WORK:-${TMPDIR:-/tmp}/msiipt-work/test}"
mkdir -p "$SP"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
dump() { # name image out
  $P rm -f "$1" >/dev/null 2>&1
  $P run -d --name "$1" --network none -e GF_PLUGINS_PREINSTALL_DISABLED=true "$2" >/dev/null
  for i in $(seq 1 90); do
    $P run --rm --network container:"$1" localhost/e2e-tools:latest curl -sf -m 3 http://127.0.0.1:3000/api/health >/dev/null 2>&1 && break; sleep 3
  done
  $P run --rm --network container:"$1" localhost/e2e-tools:latest curl -s -u admin:admin 'http://127.0.0.1:3000/api/plugins' > "$3.json"
  $P rm -f "$1" >/dev/null
  jq -r '.[] | "\(.type)\t\(.id)\t\(.signature)"' "$3.json" | sort > "$3.tsv"
  echo "$2: $(wc -l < "$3.tsv") plugins"
}
dump pd-old "$OLD" "$SP/plugins-old"
dump pd-new "$NEW" "$SP/plugins-new"
echo "=== in $OLD, missing from $NEW"; comm -23 <(cut -f1,2 "$SP/plugins-old.tsv") <(cut -f1,2 "$SP/plugins-new.tsv")
echo "=== new in $NEW"; comm -13 <(cut -f1,2 "$SP/plugins-old.tsv") <(cut -f1,2 "$SP/plugins-new.tsv")
