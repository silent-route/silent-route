#!/bin/bash
# Download the pinned Xray for both architectures.
#
#   scripts/fetch-xray.sh
#
# Results (not in git):
#   Resources/xray/xray-darwin-arm64
#   Resources/xray/xray-darwin-amd64
#   Resources/xray/LICENSE
#
# Each zip is checked against the sha256 Xray publishes next to it, and the
# binary inside against xray.pin; on a mismatch nothing is kept and the
# script fails. The helper checks the same hashes again before every start.

set -euo pipefail
cd "$(dirname "$0")/.."

pin() { awk -F' *= *' -v k="$1" '$1 == k {print $2}' xray.pin; }
VERSION=$(pin version)
OUT=Resources/xray
mkdir -p "$OUT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

for arch in arm64 amd64; do
  want=$(pin "darwin-$arch")
  dst="$OUT/xray-darwin-$arch"
  if [ -f "$dst" ] && [ "$(shasum -a 256 "$dst" | cut -d' ' -f1)" = "$want" ]; then
    echo "Xray $VERSION $arch: already present"
    continue
  fi
  case "$arch" in arm64) name=Xray-macos-arm64-v8a ;; amd64) name=Xray-macos-64 ;; esac
  url="https://github.com/XTLS/Xray-core/releases/download/v$VERSION/$name.zip"
  echo "==> downloading $name $VERSION"
  curl -fsSL --retry 3 -o "$TMP/$name.zip" "$url"
  curl -fsSL --retry 3 -o "$TMP/$name.zip.dgst" "$url.dgst"
  zipsum=$(awk '/^SHA2-256/ {print $2}' "$TMP/$name.zip.dgst")
  if [ -z "$zipsum" ] || [ "$(shasum -a 256 "$TMP/$name.zip" | cut -d' ' -f1)" != "$zipsum" ]; then
    echo "CHECKSUM MISMATCH for $name.zip (against its .dgst)" >&2
    exit 1
  fi
  mkdir -p "$TMP/$arch"
  unzip -q -o "$TMP/$name.zip" xray LICENSE -d "$TMP/$arch"
  got=$(shasum -a 256 "$TMP/$arch/xray" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    echo "CHECKSUM MISMATCH for $arch: got $got, pinned $want" >&2
    exit 1
  fi
  install -m 0755 "$TMP/$arch/xray" "$dst"
  # Its licence travels with the binary (MPL-2.0). The release also carries
  # the exact source code (scripts/package-release.sh).
  cp "$TMP/$arch/LICENSE" "$OUT/LICENSE"
  echo "Xray $VERSION $arch: ok"
done
[ -f "$OUT/LICENSE" ] || curl -fsSL --retry 3 -o "$OUT/LICENSE" "https://raw.githubusercontent.com/XTLS/Xray-core/v$VERSION/LICENSE"
