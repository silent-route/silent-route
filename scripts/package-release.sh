#!/bin/bash
# Package build/Silent Route.app as a disk image for a GitHub release.
#
#   scripts/package-release.sh
#   SR_APP_NAME="Silent Route TestBuild" scripts/package-release.sh   (build-app.sh --testbuild)
#
# Writes to build/release/:
#   Silent-Route-<version>.dmg          open it, drag Silent Route to Applications
#                                       (a TestBuild's: Silent-Route-TestBuild-<version>.dmg)
#   Silent-Route-<version>.dmg.sha256   its checksum; the in-app updater checks it
#   sing-box-<version>-source.tar.gz    the source of the bundled sing-box, as its
#                                       licence (GPL-3.0) asks of anyone passing it on
#   Xray-core-<version>-source.tar.gz   the same for Xray (MPL-2.0)

set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=${SR_APP_NAME:-"Silent Route"}
APP="build/$APP_NAME.app"
OUT=build/release
[ -d "$APP" ] || { echo "build the app first: scripts/build-app.sh" >&2; exit 1; }
VERSION=$(defaults read "$PWD/$APP/Contents/Info.plist" SRVersion)
# The updater takes only its own app's images (Identity.isOwnImage).
NAME="${APP_NAME// /-}-$VERSION.dmg"

rm -rf "$OUT"
mkdir -p "$OUT"
# The window: the app and Applications side by side, an arrow between them
# (scripts/dmg-settings.py). dmgbuild writes Finder's view settings itself,
# without scripting Finder; it is pinned in scripts/dmgbuild-requirements.txt
# (see release.yml).
DMGBUILD=${DMGBUILD:-dmgbuild}
# A disk of the same name already open would make the new one "<name> 1"
# while it is built, and that name would end up in its Finder settings.
if [ -e "/Volumes/$APP_NAME $VERSION" ]; then
  echo "eject \"/Volumes/$APP_NAME $VERSION\" first" >&2
  exit 1
fi
"$DMGBUILD" -s scripts/dmg-settings.py -D app="$APP" -D background=Resources/dmg-background.png \
  -D icon="$APP/Contents/Resources/AppIcon.icns" "$APP_NAME $VERSION" "$OUT/$NAME"
# Check the app as the in-app updater will: copied off the disk image,
# its signature must pass a strict check.
CHECK=$(mktemp -d)
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$CHECK/mnt" "$OUT/$NAME" >/dev/null
ditto "$CHECK/mnt/$APP_NAME.app" "$CHECK/$APP_NAME.app"
hdiutil detach -force "$CHECK/mnt" >/dev/null
codesign --verify --strict "$CHECK/$APP_NAME.app"
rm -rf "$CHECK"
(cd "$OUT" && shasum -a 256 "$NAME" > "$NAME.sha256")
SB=$(awk -F' *= *' '$1 == "version" {print $2}' singbox.pin)
curl -fsSL --retry 3 -o "$OUT/sing-box-$SB-source.tar.gz" \
  "https://github.com/SagerNet/sing-box/archive/refs/tags/v$SB.tar.gz"
XR=$(awk -F' *= *' '$1 == "version" {print $2}' xray.pin)
curl -fsSL --retry 3 -o "$OUT/Xray-core-$XR-source.tar.gz" \
  "https://github.com/XTLS/Xray-core/archive/refs/tags/v$XR.tar.gz"
ls -l "$OUT"
