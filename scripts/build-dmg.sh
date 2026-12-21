#!/bin/bash
# Builds dist/WiredDisplay-<version>.dmg: the host app and an Applications
# shortcut on a drawn background (scripts/dmg/make-background.py), and below
# them one "Extras" folder with README and Installation Guide.
# The iPad app is distributed via TestFlight.
# The audio driver and iPad Touch ID / Face ID unlock are installed from the app
# itself (Setup Assistant on first launch, and the Audio and Touch ID & Security
# tabs), which carries them prebuilt; the DMG has no separate installer scripts.
#
# The window layout is set by Finder (AppleScript), so this needs a logged-in
# session; the first run asks once to let Terminal (or the agent) control Finder.
#
# Signing & notarization (D-047): signed with Developer ID Application by default
# when present in the keychain (falling back to Apple Development or ad-hoc `-`).
# Pass NOTARY_PROFILE=wireddisplay-notary for public release DMGs so Apple notarizes
# and staples the DMG. Without NOTARY_PROFILE, the DMG is a local unnotarized build.
# This script never uses sudo.
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
IDENTITY="${IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
export SIGN_IDENTITY="$IDENTITY"
TS_FLAG="--timestamp"
if [[ "$IDENTITY" == "-" ]]; then
    TS_FLAG="--timestamp=none"
fi

VERSION="$(sed -n 's/.*<key>CFBundleShortVersionString<\/key><string>\(.*\)<\/string>.*/\1/p' scripts/build-host-app.sh)"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wd-dmg.XXXXXX")"
# Eject the volume this script attached (if a step failed while it was mounted), then remove the stage (CR-042).
ATTACHED_MOUNT=""
cleanup() {
  if [[ -n "$ATTACHED_MOUNT" && -d "$ATTACHED_MOUNT" ]]; then
    diskutil eject "$ATTACHED_MOUNT" >/dev/null 2>&1 || hdiutil detach -force "$ATTACHED_MOUNT" >/dev/null 2>&1 || true
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
ROOT="$STAGE/WiredDisplay"
mkdir -p "$ROOT" dist

# Host app, built and signed by the regular script into the staging folder.
INSTALL_DIR="$ROOT" WD_AUDIO_DEXT="${WD_AUDIO_DEXT:-0}" WD_TELEMETRY_DEFAULT="${WD_TELEMETRY_DEFAULT:-0}" ./scripts/build-host-app.sh >/dev/null
if [[ "${WD_AUDIO_DEXT:-0}" == "1" ]]; then
    DEXT_BUNDLE="$ROOT/WiredDisplayHost.app/Contents/Library/SystemExtensions/app.wireddisplay.host.audio.dext"
    if [[ ! -d "$DEXT_BUNDLE" ]]; then
        echo "error: WD_AUDIO_DEXT=1 DMG build missing embedded $DEXT_BUNDLE" >&2
        exit 1
    fi
    HOST_ARCHS="$(lipo -archs "$ROOT/WiredDisplayHost.app/Contents/MacOS/WiredDisplayHost")"
    DEXT_ARCHS="$(lipo -archs "$DEXT_BUNDLE/app.wireddisplay.host.audio")"
    if [[ "$HOST_ARCHS" != "arm64" || "$DEXT_ARCHS" != "arm64" ]]; then
        echo "error: expected arm64-only binaries (host='$HOST_ARCHS', dext='$DEXT_ARCHS')" >&2
        exit 1
    fi
    MIN_OS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$ROOT/WiredDisplayHost.app/Contents/Info.plist")"
    if [[ "$MIN_OS" != "14.0" ]]; then
        echo "error: expected LSMinimumSystemVersion 14.0, got '$MIN_OS'" >&2
        exit 1
    fi
    codesign --verify --strict --deep "$DEXT_BUNDLE"
    codesign --verify --strict --deep "$ROOT/WiredDisplayHost.app"
fi
ln -s /Applications "$ROOT/Applications"

if [[ "$IDENTITY" == "-" ]]; then
    GATEKEEPER_EN="Local ad-hoc build: on first launch, approve it in System Settings > Privacy & Security > \"Open Anyway\"."
elif [[ -n "${NOTARY_PROFILE:-}" ]]; then
    GATEKEEPER_EN="Signed with Apple Developer ID."
else
    GATEKEEPER_EN="Signed with Apple Developer ID (local build). If macOS blocks first launch, approve it in System Settings > Privacy & Security > \"Open Anyway\"."
fi

DOCS="$ROOT/Extras"
mkdir -p "$DOCS"
cat > "$DOCS/README.txt" <<EOF
WiredDisplay $VERSION - use an iPad as a display for this Mac

1. Drag WiredDisplayHost to /Applications and open it.
   (/Applications is required by macOS for the built-in WiredDisplay Camera extension.)
   It lives in the menu bar (screen + USB icon); there is no Dock icon.
   On first launch, its Setup Assistant walks through permissions and optional extras.
2. Grant Screen Recording (required), and Accessibility if you want touch,
   stylus, or keyboard input from your iPad.
3. Connect over USB-C or encrypted local Wi-Fi:
   - iPad: plug in USB-C. A new iPad pairs over the cable once; then Auto or
     Wi-Fi in Settings > General works for it.
4. Optional extras (all managed from Settings...):
   - Settings > Audio: installs or removes "iPad Speaker" and "iPad Microphone"
     (deactivates only AudioDriverKit without touching Camera or Touch ID).
     Moving WiredDisplayHost.app to Trash deactivates all bundled system
     extensions (Audio and Camera).
   - Settings > Camera: installs the native "WiredDisplay Camera" extension (no OBS needed).
   - Settings > Biometrics & Security: installs iPad Touch ID / Face ID for sudo, Lock Screen, and admin dialogs.

$GATEKEEPER_EN
EOF

cp docs/share/INSTALLATION-GUIDE.txt "$DOCS/INSTALLATION-GUIDE.txt"

# Volume icon: macOS's own removable-drive icon (taken from this Mac, not stored in the repo)
# with the app's artwork printed on its face. Then the window background (1x + 2x in one TIFF).
swift scripts/dmg/render-app-icon.swift "$ROOT/WiredDisplayHost.app" "$STAGE/app1024.png"
iconutil -c iconset /System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns -o "$STAGE/drive.iconset"
python3 scripts/dmg/make-volume-icon.py "$STAGE/app1024.png" "$STAGE/drive.iconset/icon_512x512@2x.png" "$STAGE/volume.iconset"
iconutil -c icns "$STAGE/volume.iconset" -o "$ROOT/.VolumeIcon.icns"
mkdir -p "$ROOT/.background"
python3 scripts/dmg/make-background.py "$STAGE"
tiffutil -cathidpicheck "$STAGE/background.png" "$STAGE/background@2x.png" -out "$ROOT/.background/background.tiff" 2>/dev/null

DMG="dist/WiredDisplay-${VERSION}${DMG_SUFFIX:-}.dmg"
rm -f "$DMG"
xattr -cr "$ROOT"
RW="$STAGE/rw.dmg"
VOLNAME="WiredDisplay $VERSION"
hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$ROOT" -fs HFS+ -format UDRW -size 200m -ov "$RW"
# Mount where Finder sees it, mark the custom volume icon, and let Finder lay out the window:
# the main row (app -> Applications) on the drawn arrow, the extras row below the divider.
# Positions are icon centres in points and match scripts/dmg/make-background.py.
MOUNT="/Volumes/$VOLNAME"
[[ -d "$MOUNT" ]] && { echo "error: $MOUNT is already mounted; eject it first" >&2; exit 1; }
diskutil image attach --mountPoint "$MOUNT" "$RW" >/dev/null
ATTACHED_MOUNT="$MOUNT"
SetFile -a C "$MOUNT" 2>/dev/null || true
osascript <<OSA
tell application "Finder"
    tell disk "$VOLNAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 840, 652}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 96
        set text size of opts to 12
        set background picture of opts to file ".background:background.tiff"
        set position of item "WiredDisplayHost.app" of container window to {170, 196}
        set position of item "Applications" of container window to {470, 196}
        set position of item "Extras" of container window to {150, 398}
        close
        open
        delay 1
        close
    end tell
end tell
OSA
rm -rf "$MOUNT/.fseventsd"
sync
diskutil eject "$MOUNT" >/dev/null
ATTACHED_MOUNT=""
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"

[ -n "$IDENTITY" ] && codesign --force "$TS_FLAG" --sign "$IDENTITY" "$DMG"
hdiutil verify -quiet "$DMG"
if [[ -n "${NOTARY_PROFILE:-}" && "$IDENTITY" != "-" ]]; then
    echo "submitting $DMG for Apple notarization (profile: $NOTARY_PROFILE)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
fi
echo "built $DMG ($(du -h "$DMG" | cut -f1))"
