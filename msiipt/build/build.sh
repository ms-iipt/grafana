#!/usr/bin/env bash
# Builds docker.io/msiipt/grafana the way 13.4.1-fix was built. Steps, in order:
#   backend   Go binary for linux/amd64                      -> bin/linux/amd64/grafana
#   frontend  frontend bundle, built for the host CPU         -> dist/frontend
#   plugins   bundled plugins from msiipt/plugins.tsv         -> data/plugins-bundled
#   targz     release tarball of the three above              -> dist/grafana_<VERSION>_local_linux_amd64.tar.gz
#   image     final-distroless image, tagged <VERSION>-<PATCH> (13.4.1-fix)
#   export    image file for the air-gapped server, after two gates: none of this machine's paths in
#             the image, and Trivy CRITICAL/HIGH/secrets at 0
#                                                             -> dist/msiipt-grafana-<VERSION>-<PATCH>/
# Usage: msiipt/build/build.sh [step ...]   (no steps runs all of them)
# Example for a second fix build of the same version: PATCH=fix2 msiipt/build/build.sh image export
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
VERSION="${VERSION:-13.4.1}"
PATCH="${PATCH:-fix}"
# Upstream release commit the build is based on: embedded as the version's commit, and the source of
# SOURCE_DATE_EPOCH. Keep the Dockerfile's org.opencontainers.image.version/revision labels in step.
RELEASE_COMMIT="${RELEASE_COMMIT:-fe71560c5b99cec28dd57b2ebd72aae7bdd6212b}"
IMAGE="${IMAGE:-docker.io/msiipt/grafana}"
P="${PODMAN:-$(command -v podman || echo /opt/podman/bin/podman)}"
TRIVY="${TRIVY:-trivy}"
JS_PLATFORM="${JS_PLATFORM:-linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')}"
TGZ="dist/grafana_${VERSION}_local_linux_amd64.tar.gz"
BUNDLE="dist/msiipt-grafana-${VERSION}-${PATCH}"
FILE="grafana-${VERSION}-${PATCH}.tar"

backend() {
  CGO_ENABLED=0 GOOS=linux GOARCH=amd64 make build-go BUILD_VERSION="$VERSION" COMMIT_SHA="$RELEASE_COMMIT"
  go version -m bin/linux/amd64/grafana | grep -E -w 'go1\.[0-9.]+|golang.org/x/net' | head -3
}

frontend() {
  # The frontend output does not depend on the CPU, so build it natively instead of under emulation.
  "$P" build --platform "$JS_PLATFORM" --build-arg JS_PLATFORM="$JS_PLATFORM" --target js-builder \
    --tag "localhost/grafana-js-builder:$VERSION" -f Dockerfile .
  rm -rf dist/frontend
  mkdir -p dist
  "$P" rm -f gf-js-extract >/dev/null 2>&1 || true
  "$P" create --name gf-js-extract "localhost/grafana-js-builder:$VERSION" >/dev/null
  "$P" cp gf-js-extract:/tmp/grafana/dist/frontend ./dist/frontend
  "$P" rm gf-js-extract >/dev/null
}

plugins() {
  bash msiipt/build/plugins.sh
}

targz() {
  TARGZ_PACKAGE_NAME=grafana BUILD_VERSION="$VERSION" BUILD_NUMBER=local OS=linux ARCH=amd64 bash scripts/build-targz.sh
}

image() {
  "$P" build --platform linux/amd64 --skip-unused-stages=true \
    --build-arg GRAFANA_TGZ="$TGZ" --build-arg GO_SRC=tgz-builder --build-arg JS_SRC=tgz-builder \
    --build-arg SOURCE_DATE_EPOCH="$(git log -1 --format=%ct "$RELEASE_COMMIT")" --build-arg SLIM=false \
    --target final-distroless --tag "$IMAGE:$VERSION-$PATCH" -f Dockerfile .
}

export_image() {
  mkdir -p "$BUNDLE"
  rm -f "$BUNDLE/$FILE" "$BUNDLE/$FILE.gz" "$BUNDLE/$FILE.gz.sha256"
  "$P" save --format docker-archive -o "$BUNDLE/$FILE" "$IMAGE:$VERSION-$PATCH"
  # The rebuilt plugin binaries in 13.4.0-p1 carried this machine's home directory, user name
  # included. The layers in the saved file are uncompressed, so a plain search covers every file.
  local leaks
  leaks=$(LC_ALL=C grep -a -o -i -F -e "$HOME/" -e "$(hostname -s)" -e "msiipt-work/" ${TMPDIR:+-e "${TMPDIR%/}/"} \
    "$BUNDLE/$FILE" | sort | uniq -c || true)
  if [ -n "$leaks" ]; then
    printf "This machine's paths are in %s:\n%s\n" "$BUNDLE/$FILE" "$leaks" >&2
    exit 1
  fi
  # The vulnerability DB is ~150 MiB. The default 5-minute timeout covers its download too, and on this
  # network HTTP/2 downloads of it were reset at 100 MiB, so it gets a longer timeout and HTTP/1.1.
  GODEBUG=http2client=0 "$TRIVY" image --quiet --timeout 15m --input "$BUNDLE/$FILE" --scanners vuln,secret --severity CRITICAL,HIGH --exit-code 1
  gzip -6 "$BUNDLE/$FILE"
  (cd "$BUNDLE" && shasum -a 256 "$FILE.gz" > "$FILE.gz.sha256")
  cp msiipt/deploy/docker-compose.yml msiipt/deploy/README.md msiipt/deploy/GUIDE.md "$BUNDLE/"
  # The image has them too. The files are for importing a dashboard again after changing it.
  mkdir -p "$BUNDLE/dashboards"
  cp msiipt/provisioning/dashboards/msiipt/*.json "$BUNDLE/dashboards/"
  grep -q "image: $IMAGE:$VERSION-$PATCH" "$BUNDLE/docker-compose.yml" ||
    echo "WARNING: update the image line in msiipt/deploy/docker-compose.yml to $IMAGE:$VERSION-$PATCH" >&2
  ls -la "$BUNDLE"
}

steps=("$@")
[ ${#steps[@]} -gt 0 ] || steps=(backend frontend plugins targz image export)
for step in "${steps[@]}"; do
  echo "##### $step"
  case "$step" in
    backend | frontend | plugins | targz | image) "$step" ;;
    export) export_image ;;
    *) echo "unknown step: $step (backend frontend plugins targz image export)" >&2; exit 2 ;;
  esac
done
