#!/usr/bin/env bash
# Rebuilds data/plugins-bundled from msiipt/plugins.tsv:
#   1. Downloads the official package of every listed plugin, at its pinned version, from grafana.com.
#      scripts/download-catalog-plugins.sh checks each download against the catalog's sha256.
#   2. For each plugin with a rebuild_repo, fetches that upstream release commit, applies
#      patches/<repo>.patch and builds the linux/amd64 backend with the patched Go toolchain. The patches
#      bump golang.org/x/net and related modules. The Redis one also moves to a newer plugin SDK and makes
#      live panels show an outage instead of the last known values.
#   3. Swaps that backend into the official package and deletes MANIFEST.txt. The signature no longer
#      matches the files, and Grafana loads these plugins only because the image allow-lists them.
# Usage: msiipt/build/plugins.sh [output dir, default data/plugins-bundled]
# Needs go, git, curl, jq, unzip, openssl, and access to grafana.com, github.com and the Go module proxy.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:-$ROOT/data/plugins-bundled}"
# Outside the repo, so plugin sources and downloads never reach git or the image build context.
WORK="${WORK:-${TMPDIR:-/tmp}/msiipt-work/plugins}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.4.1}"
MANIFEST="$ROOT/msiipt/plugins.tsv"
# -trimpath keeps this machine's paths, and the user name in them, out of the binaries; the plugin
# SDK's build step does not set it.
export GOTOOLCHAIN="${GOTOOLCHAIN:-go1.27.5}" GOWORK=off GOFLAGS="${GOFLAGS:+$GOFLAGS }-trimpath"

rm -rf "${WORK:?}"
mkdir -p "$WORK/official" "$WORK/src"

specs=$(grep -v '^#' "$MANIFEST" | awk -F'\t' '{ printf "%s%s:%s", (n++ ? "," : ""), $1, $2 }')
bash "$ROOT/scripts/download-catalog-plugins.sh" --os linux --arch amd64 --grafana-version "$GRAFANA_VERSION" \
  --no-default-catalog-plugins --plugins "$specs" --out "$WORK/official"

grep -v '^#' "$MANIFEST" | while IFS=$'\t' read -r id version _type repo commit fips; do
  [ "$repo" = "-" ] && continue
  name="${repo#*/}"
  src="$WORK/src/$name"
  echo "=== $id $version: $repo@${commit:0:7} + patches/$name.patch ($(go env GOVERSION))"
  mkdir -p "$src"
  git -C "$src" init -q
  git -C "$src" remote add origin "https://github.com/$repo.git"
  git -C "$src" fetch -q --depth 1 origin "$commit"
  git -C "$src" checkout -q FETCH_HEAD
  git -C "$src" apply "$HERE/patches/$name.patch"

  # The Magefiles only expose buildAll (8 platforms); call the SDK build step they use, for linux/amd64 only.
  mkdir -p "$src/zz_localbuild"
  cat > "$src/zz_localbuild/main.go" <<'EOF'
package main

import (
	"log"

	"github.com/grafana/grafana-plugin-sdk-go/build"
)

func main() {
	if err := (build.Build{}).Linux(); err != nil {
		log.Fatal(err)
	}
}
EOF
  # gofips140 mirrors a default set in that repo's Magefile.
  if [ "$fips" != "-" ]; then
    (cd "$src" && GOFIPS140="$fips" go run ./zz_localbuild)
  else
    (cd "$src" && go run ./zz_localbuild)
  fi

  pkg="$WORK/official/$id"
  find "$pkg" -maxdepth 1 -type f \( -name 'gpx_*' -o -name '*_linux_*' -o -name '*_darwin_*' -o -name '*_windows_*' -o -name '*_freebsd_*' \) -delete
  cp "$src"/dist/*_linux_amd64 "$src/dist/go_plugin_build_manifest" "$pkg/"
  rm -f "$pkg/MANIFEST.txt"
done

rm -rf "${OUT:?}"
mkdir -p "$OUT"
cp -a "$WORK/official/." "$OUT/"

printf '%-32s %-9s %-8s %s\n' PLUGIN VERSION SIGNED "BACKEND (Go / x/net)"
for d in "$OUT"/*/; do
  id=$(basename "$d")
  backend="-"
  b=$(find "$d" -maxdepth 1 -type f \( -name 'gpx_*' -o -name '*_linux_amd64' \) | head -1)
  [ -n "$b" ] && backend=$(go version -m "$b" | awk 'NR==1 { g=$2 } $1=="dep" && $2=="golang.org/x/net" { n=$3 } END { printf "%s / %s", g, (n ? n : "none") }')
  printf '%-32s %-9s %-8s %s\n' "$id" "$(jq -r .info.version "$d/plugin.json")" "$([ -f "$d/MANIFEST.txt" ] && echo yes || echo no)" "$backend"
done
