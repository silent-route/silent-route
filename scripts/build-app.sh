#!/bin/bash
# Build build/Silent Route.app — one universal bundle for Intel and Apple Silicon.
#
#   scripts/build-app.sh            release build
#   scripts/build-app.sh --debug    debug build (faster, unoptimised)
#   scripts/build-app.sh --testbuild  Silent Route TestBuild: an app of its own
#                                   (VPNCore/Identity.swift), installed next to
#                                   the release with its own helper and files
#
# Needs only the Command Line Tools: each architecture is compiled separately
# with --triple and merged with lipo, so no Xcode build system is involved.
#
# Bundle layout:
#   Contents/MacOS/SilentRoute             the app
#   Contents/MacOS/SilentRouteHelper       root helper (copied out at install)
#   Contents/MacOS/sroute                    command line
#   Contents/Helpers/Silent Route Menu.app   the menu bar item (agent app, no Dock icon)
#   Contents/Resources/install-helper.sh  run as root by the app
#   Contents/Resources/sing-box/          pinned binaries for both CPUs, their licence
#   Contents/Resources/xray/              the same for Xray (VLESS Reality)

set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release
DEMO=0
TESTBUILD=0
case "${1:-}" in
  --debug) CONFIG=debug ;;
  # The UI demo: the app alone, with a helper in memory (DemoBackend) — no
  # helper, CLI or sing-box in the bundle, its own bundle id and settings,
  # so it runs next to the real app and never touches the network.
  --demo) DEMO=1 ;;
  # Compiled with SR_TESTBUILD: every name the app, helper and installer
  # use is the TestBuild's own, so the two never touch each other's files
  # and removing one leaves the other.
  --testbuild) TESTBUILD=1 ;;
esac

# A test build carries another name (SR_APP_NAME="Silent Route TestBuild"),
# so it is not taken for the release in Finder, the Dock or Login Items;
# the bundle id stays, so it works with the same helper and settings.
APP_NAME=${SR_APP_NAME:-"Silent Route"}
BUNDLE_ID="org.silentroute.app"
SCRATCH=.build
SWIFT_FLAGS=()
if [ "$DEMO" = 1 ]; then
  APP_NAME=${SR_APP_NAME:-"Silent Route UI Demo"}
  BUNDLE_ID="org.silentroute.app.uidemo"
  # Its own build folder: the flag must not leak into the real app's objects.
  SCRATCH=.build-demo
  SWIFT_FLAGS=(-Xswiftc -DSR_DEMO)
fi
if [ "$TESTBUILD" = 1 ]; then
  APP_NAME="Silent Route TestBuild"
  BUNDLE_ID="org.silentroute.testbuild"
  SCRATCH=.build-testbuild
  SWIFT_FLAGS=(-Xswiftc -DSR_TESTBUILD)
fi
MIN_OS="14.0"
# The release version comes from the latest tag (v1.2.3) unless SR_VERSION
# says otherwise; the build string tells builds apart (the app offers to
# update the helper when they differ).
# FULL_VERSION may carry a pre-release suffix (1.0.0-beta); macOS wants
# only the numbers in CFBundleShortVersionString.
LAST_TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
FULL_VERSION=${SR_VERSION:-${LAST_TAG#v}}
FULL_VERSION=${FULL_VERSION:-1.0.0-dev}
SHORT_VERSION=${FULL_VERSION%%-*}
VERSION=$(git describe --tags --always --dirty 2>/dev/null || echo "$FULL_VERSION")
# Where the app looks for updates: "owner/repo" on GitHub. The release
# workflow sets it to the repository it runs in; local builds read
# scripts/release.env and may leave it empty (no update checks).
# shellcheck source=release.env
[ -f scripts/release.env ] && source scripts/release.env
UPDATE_REPOSITORY=${SR_UPDATE_REPOSITORY:-${UPDATE_REPOSITORY:-}}
PRODUCTS=(SilentRoute SilentRouteHelper sroute)
[ "$DEMO" = 1 ] && PRODUCTS=(SilentRoute)
# The menu bar agent: an app of its own inside this one (Contents/Helpers).
AGENT_PRODUCT=SilentRouteMenu
AGENT_NAME="$APP_NAME Menu"
AGENT_ID="$BUNDLE_ID.menu"

[ -x Resources/sing-box/sing-box-darwin-arm64 ] && [ -x Resources/sing-box/sing-box-darwin-amd64 ] \
  && [ -f Resources/sing-box/LICENSE ] || scripts/fetch-sing-box.sh
[ "$DEMO" = 1 ] || { [ -x Resources/xray/xray-darwin-arm64 ] && [ -x Resources/xray/xray-darwin-amd64 ] \
  && [ -f Resources/xray/LICENSE ]; } || scripts/fetch-xray.sh

for arch in arm64 x86_64; do
  echo "==> building $arch ($CONFIG)"
  for p in "${PRODUCTS[@]}" "$AGENT_PRODUCT"; do
    swift build -c "$CONFIG" --scratch-path "$SCRATCH" --triple "$arch-apple-macosx$MIN_OS" --product "$p" ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\]' || true
    [ -x "$SCRATCH/$arch-apple-macosx/$CONFIG/$p" ] || { echo "build of $p ($arch) failed" >&2; exit 1; }
  done
done

APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/sing-box" "$APP/Contents/Resources/xray"

for p in "${PRODUCTS[@]}"; do
  lipo -create "$SCRATCH/arm64-apple-macosx/$CONFIG/$p" "$SCRATCH/x86_64-apple-macosx/$CONFIG/$p" \
    -output "$APP/Contents/MacOS/$p"
done

AGENT="$APP/Contents/Helpers/$AGENT_NAME.app"
mkdir -p "$AGENT/Contents/MacOS" "$AGENT/Contents/Resources"
lipo -create "$SCRATCH/arm64-apple-macosx/$CONFIG/$AGENT_PRODUCT" "$SCRATCH/x86_64-apple-macosx/$CONFIG/$AGENT_PRODUCT" \
  -output "$AGENT/Contents/MacOS/$AGENT_PRODUCT"

cp Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"
# A test build's icon carries a red mark (make-icon.swift --test-build).
if [ "$APP_NAME" != "Silent Route" ]; then
  swift scripts/make-icon.swift --test-build "$APP/Contents/Resources/AppIcon.icns"
fi
if [ "$DEMO" = 0 ]; then
  cp Resources/sing-box/LICENSE "$APP/Contents/Resources/sing-box/LICENSE"
  install -m 0755 Resources/install-helper.sh "$APP/Contents/Resources/"
  install -m 0755 Resources/sing-box/sing-box-darwin-arm64 Resources/sing-box/sing-box-darwin-amd64 \
    "$APP/Contents/Resources/sing-box/"
  cp Resources/xray/LICENSE "$APP/Contents/Resources/xray/LICENSE"
  install -m 0755 Resources/xray/xray-darwin-arm64 Resources/xray/xray-darwin-amd64 "$APP/Contents/Resources/xray/"
  if [ "$TESTBUILD" = 1 ]; then
    # The installer's names (see its "Who this is"), the TestBuild's.
    sed -i '' \
      -e 's|^NAME="Silent Route"$|NAME="Silent Route TestBuild"|' \
      -e 's|^BUNDLE_ID="org.silentroute.app"$|BUNDLE_ID="org.silentroute.testbuild"|' \
      -e 's|^GROUP="_silentroute"$|GROUP="_silentroutetest"|' \
      -e 's|^ANCHOR_NAME="silentroute"$|ANCHOR_NAME="silentroute-testbuild"|' \
      -e 's|^CLI_LINK="sroute"$|CLI_LINK="sroute-testbuild"|' \
      "$APP/Contents/Resources/install-helper.sh"
    [ "$(grep -cE '^(NAME="Silent Route TestBuild"|BUNDLE_ID="org.silentroute.testbuild"|GROUP="_silentroutetest"|ANCHOR_NAME="silentroute-testbuild"|CLI_LINK="sroute-testbuild")$' \
      "$APP/Contents/Resources/install-helper.sh")" = 5 ] || { echo "the installer's names were not all changed" >&2; exit 1; }
  fi
else
  rmdir "$APP/Contents/Resources/sing-box" "$APP/Contents/Resources/xray"
fi
# Only the real app opens .srprofile files from Finder.
if [ "$DEMO" = 0 ]; then
  DOCUMENT_TYPES="  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key>         <string>$BUNDLE_ID.profile</string>
      <key>UTTypeDescription</key>        <string>$APP_NAME Profile</string>
      <key>UTTypeConformsTo</key>         <array><string>public.json</string><string>public.data</string></array>
      <key>UTTypeIconFile</key>           <string>AppIcon</string>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>srprofile</string></array></dict>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>         <string>$APP_NAME Profile</string>
      <key>CFBundleTypeRole</key>         <string>Viewer</string>
      <key>LSHandlerRank</key>            <string>Owner</string>
      <key>LSItemContentTypes</key>       <array><string>$BUNDLE_ID.profile</string></array>
    </dict>
  </array>"
else
  DOCUMENT_TYPES=""
  UPDATE_REPOSITORY=""
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>                 <string>$APP_NAME</string>
  <key>CFBundleDisplayName</key>          <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>           <string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key>           <string>SilentRoute</string>
  <key>CFBundleIconFile</key>             <string>AppIcon</string>
  <key>CFBundlePackageType</key>          <string>APPL</string>
  <key>CFBundleShortVersionString</key>   <string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key>              <string>$VERSION</string>
  <key>SRVersion</key>                    <string>$FULL_VERSION</string>
  <key>SRUpdateRepository</key>           <string>$UPDATE_REPOSITORY</string>
  <key>LSMinimumSystemVersion</key>       <string>$MIN_OS</string>
  <key>LSApplicationCategoryType</key>    <string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key>      <true/>
  <key>NSPrincipalClass</key>             <string>NSApplication</string>
  <!-- .srprofile: a profile as JSON. Double-click in Finder imports it. -->
$DOCUMENT_TYPES
</dict>
</plist>
EOF

# The agent: LSUIElement — no Dock icon, no menu bar of its own; macOS lets
# such an app's menus into other apps' full-screen spaces.
cp "$APP/Contents/Resources/AppIcon.icns" "$AGENT/Contents/Resources/"
cat > "$AGENT/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>                 <string>$AGENT_NAME</string>
  <key>CFBundleDisplayName</key>          <string>$AGENT_NAME</string>
  <key>CFBundleIdentifier</key>           <string>$AGENT_ID</string>
  <key>CFBundleExecutable</key>           <string>$AGENT_PRODUCT</string>
  <key>CFBundleIconFile</key>             <string>AppIcon</string>
  <key>CFBundlePackageType</key>          <string>APPL</string>
  <key>CFBundleShortVersionString</key>   <string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key>              <string>$VERSION</string>
  <key>SRVersion</key>                    <string>$FULL_VERSION</string>
  <key>LSMinimumSystemVersion</key>       <string>$MIN_OS</string>
  <key>LSUIElement</key>                  <true/>
  <key>NSHighResolutionCapable</key>      <true/>
  <key>NSPrincipalClass</key>             <string>NSApplication</string>
</dict>
</plist>
EOF

# Sign inside out with the local identity; each executable gets its own
# identifier, which the helper's XPC requirement checks.
# shellcheck source=signing.sh
source scripts/signing.sh
sign_begin
trap sign_end EXIT
if [ "$DEMO" = 0 ]; then
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.helper" --timestamp=none "$APP/Contents/MacOS/SilentRouteHelper"
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.cli" --timestamp=none "$APP/Contents/MacOS/sroute"
fi
codesign --force --sign "$IDENTITY" --identifier "$AGENT_ID" --timestamp=none "$AGENT"
# sing-box and Xray keep their upstream ad-hoc signatures: their sha256 is
# pinned and re-signing would change it.
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$APP"
sign_end
trap - EXIT

codesign --verify --strict "$APP" && echo "==> signature ok"
for p in "${PRODUCTS[@]}"; do printf '%-18s %s\n' "$p" "$(lipo -archs "$APP/Contents/MacOS/$p")"; done
printf '%-18s %s\n' "$AGENT_PRODUCT" "$(lipo -archs "$AGENT/Contents/MacOS/$AGENT_PRODUCT")"
echo "==> $APP"
