#!/bin/bash
# Builds WiredDisplayHost.app (menu-bar app, no Dock icon) into build/.
#
# Signed with the first "Apple Development" identity in the keychain so the
# app keeps a stable designated requirement (team + bundle ID): Screen
# Recording and Accessibility grants then survive rebuilds (RISKS R-15).
# Override with SIGN_IDENTITY="<sha1 or name>" or SIGN_IDENTITY=- (ad hoc).
#
# Not sandboxed (usbmuxd socket + private CGVirtualDisplay); not notarized.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --product WiredDisplayHost
BIN="$(swift build -c "$CONFIG" --show-bin-path)/WiredDisplayHost"

# Assemble and sign OUTSIDE the project: ~/Documents is synced by iCloud Drive
# here, which tags files with com.apple.fileprovider attributes that codesign
# rejects and creates "… 2.app" conflict copies.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wd-host-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/WiredDisplayHost.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/WiredDisplayHost"
# No debug map in shipped binaries: it holds absolute build paths (the
# builder's home folder). Symbol names stay; only the debug entries go.
strip -S "$APP/Contents/MacOS/WiredDisplayHost"
mkdir -p "$APP/Contents/Resources/TouchID" "$APP/Contents/Resources/Audio"
cp macOSHost/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" # scripts/make-icons.sh
if [[ -f macOSHost/Resources/Assets.car ]]; then
  cp macOSHost/Resources/Assets.car "$APP/Contents/Resources/Assets.car"
fi
for icon_png in StatusIcon-Connected.png StatusIcon-Waiting.png StatusIcon-NoConnection.png; do
  if [[ -f "macOSHost/Resources/$icon_png" ]]; then
    cp "macOSHost/Resources/$icon_png" "$APP/Contents/Resources/$icon_png"
  fi
done
# The Setup Assistant's welcome photo (the iPad app's WelcomeHero, 1600 px JPEG).
cp macOSHost/Resources/WelcomeHero.jpg "$APP/Contents/Resources/WelcomeHero.jpg"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}"
IDENTITY="${IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
export SIGN_IDENTITY="$IDENTITY"
TS_FLAG="--timestamp"
if [[ "$IDENTITY" == "-" ]]; then
  TS_FLAG="--timestamp=none"
fi

# The audio driver ("iPad Speaker", "iPad Microphone") and its native macOS Installer
# package (when a Developer ID Installer identity is available), plus Terminal scripts
# as fallback for source builds.
# The driver lets only this host use its hidden devices (CL-020), so it needs the bundle ID the
# host is signed with: the provisioning profile's ID when one is used below, else the default.
DRIVER_HOST_BUNDLE_ID="dev.wireddisplay.host"
DRIVER_PROFILE_DIR="docs/evidence/profiles"
if [[ ! -d "$DRIVER_PROFILE_DIR" ]]; then
  DRIVER_GIT_COMMON="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  [[ -n "$DRIVER_GIT_COMMON" ]] && DRIVER_PROFILE_DIR="$DRIVER_GIT_COMMON/../docs/evidence/profiles"
fi
DRIVER_HOST_PROFILE="${HOST_PROFILE:-$DRIVER_PROFILE_DIR/WiredDisplayHost.provisionprofile}"
if [[ -f "$DRIVER_HOST_PROFILE" && "$IDENTITY" != "-" ]]; then
  DRIVER_PROF_PLIST="$STAGE/driver-host-profile.plist"
  security cms -D -i "$DRIVER_HOST_PROFILE" > "$DRIVER_PROF_PLIST" 2>/dev/null
  DRIVER_APP_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$DRIVER_PROF_PLIST")"
  DRIVER_TEAM_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.team-identifier" "$DRIVER_PROF_PLIST")"
  DRIVER_HOST_BUNDLE_ID="${DRIVER_APP_ID#${DRIVER_TEAM_ID}.}"
fi
OUT="$STAGE/driver" WD_AUDIO_HOST_BUNDLE_ID="$DRIVER_HOST_BUNDLE_ID" ./scripts/build-audio-driver.sh >/dev/null
ditto "$STAGE/driver/WiredDisplayAudio.driver" "$APP/Contents/Resources/Audio/WiredDisplayAudio.driver"
INSTALLER_IDENTITY="${INSTALLER_SIGN_IDENTITY:-$(security find-identity -v -p basic | awk '/Developer ID Installer/ {print $2; exit}')}"
if [[ -n "$INSTALLER_IDENTITY" ]]; then
  PKG_ROOT="$STAGE/audio-pkg-root"
  PKG_SCRIPTS="$STAGE/audio-pkg-scripts"
  mkdir -p "$PKG_ROOT/Library/Audio/Plug-Ins/HAL" "$PKG_SCRIPTS"
  ditto "$STAGE/driver/WiredDisplayAudio.driver" "$PKG_ROOT/Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver"
  cat > "$PKG_SCRIPTS/postinstall" <<'POST'
#!/bin/bash
set -euo pipefail
DEST="/Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
chown -R root:wheel "$DEST"
chmod -R a+rX "$DEST"
killall coreaudiod 2>/dev/null || true
exit 0
POST
  chmod +x "$PKG_SCRIPTS/postinstall"
  pkgbuild --quiet \
    --root "$PKG_ROOT" \
    --scripts "$PKG_SCRIPTS" \
    --identifier "app.wireddisplay.audio.pkg" \
    --version "0.1.0" \
    --install-location "/" \
    "$STAGE/WiredDisplayAudio-unsigned.pkg"
  productsign --timestamp --sign "$INSTALLER_IDENTITY" \
    "$STAGE/WiredDisplayAudio-unsigned.pkg" \
    "$APP/Contents/Resources/Audio/WiredDisplayAudio.pkg" >/dev/null
fi
cat > "$APP/Contents/Resources/Audio/InstallAudioDriver.command" <<'CMD'
#!/bin/bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/WiredDisplayAudio.driver"
DEST=/Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver
echo "WiredDisplay: install the audio driver"
echo
echo "Adds \"iPad Speaker\" and \"iPad Microphone\" to macOS Sound settings."
echo "macOS asks for your Mac password once. Mac sound stops for a second while Core Audio restarts."
echo
if [[ ! -d "$SRC" ]]; then
    echo "The driver is missing from WiredDisplayHost.app. Re-install the app, then try again."
    exit 1
fi
# Replace the whole bundle: copying over an older one could leave its files behind.
# Copy next to it first, so a failed copy leaves the installed driver in place (CR-043).
STAGED="$DEST.installing"
sudo rm -rf "$STAGED"
if ! sudo ditto "$SRC" "$STAGED" || [[ ! -f "$STAGED/Contents/Info.plist" ]]; then
    sudo rm -rf "$STAGED"
    echo "Could not copy the driver; the installed one (if any) is unchanged."
    exit 1
fi
sudo rm -rf "$DEST"
sudo mv "$STAGED" "$DEST"
# Remove Gatekeeper quarantine inherited from downloaded DMGs so coreaudiod loads the HAL plugin.
sudo xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
sudo chown -R root:wheel "$DEST"
sudo chmod -R a+rX "$DEST"
sudo killall coreaudiod || true
sleep 1.5
echo
AUDIO_DEVICES="$(system_profiler SPAudioDataType 2>/dev/null || true)"
HAS_SPEAKER=0; HAS_MIC=0
grep -q "iPad Speaker" <<<"$AUDIO_DEVICES" && HAS_SPEAKER=1
grep -q "iPad Microphone" <<<"$AUDIO_DEVICES" && HAS_MIC=1
if [[ $HAS_SPEAKER == 1 && $HAS_MIC == 1 ]]; then
    echo "Done. Verified: \"iPad Speaker\" and \"iPad Microphone\" are active in Core Audio."
elif [[ $HAS_SPEAKER == 1 || $HAS_MIC == 1 ]]; then
    # Check each device on its own (CR-044).
    [[ $HAS_SPEAKER == 1 ]] && echo "Done. \"iPad Speaker\" is active; \"iPad Microphone\" is not yet."
    [[ $HAS_MIC == 1 ]] && echo "Done. \"iPad Microphone\" is active; \"iPad Speaker\" is not yet."
    echo "If it stays missing, reboot your Mac once so Core Audio reloads HAL plugins."
else
    echo "Done. Open the WiredDisplay menu bar panel (Audio tab) to confirm the driver is active."
    echo "If it still shows Not active, reboot your Mac once so Core Audio reloads HAL plugins."
fi
CMD
cat > "$APP/Contents/Resources/Audio/UninstallAudioDriver.command" <<'CMD'
#!/bin/bash
set -euo pipefail
DEST=/Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver
echo "WiredDisplay: uninstall the audio driver"
echo
if [[ ! -d "$DEST" ]]; then
    echo "The audio driver is not installed. Nothing to remove."
    exit 0
fi
echo "Removes \"iPad Speaker\" and \"iPad Microphone\" from macOS Sound settings."
echo "macOS asks for your Mac password once. Mac sound stops for a second while Core Audio restarts."
echo
sudo rm -rf "$DEST"
sudo killall coreaudiod || true
echo
echo "Done. Open the WiredDisplay menu bar panel to see the driver's status."
CMD
chmod +x "$APP/Contents/Resources/Audio/InstallAudioDriver.command" "$APP/Contents/Resources/Audio/UninstallAudioDriver.command"

# Bundle prebuilt Touch ID / Face ID PAM + AuthorizationPlugin modules and scripts
# so users can install, repair, or uninstall directly from the menu-bar Touch ID tab.
OUT="$APP/Contents/Resources/TouchID" ./scripts/build-pam-modules.sh >/dev/null 2>&1
cp scripts/install-pam.sh scripts/uninstall-pam.sh scripts/verify-auth-modules.sh "$APP/Contents/Resources/TouchID/"
cat > "$APP/Contents/Resources/TouchID/InstallTouchID.command" <<'CMD'
#!/bin/bash
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
KEY="$HOME/Library/Caches/dev.wireddisplay.host/last_biometric_key.b64"
echo "WiredDisplay — Install Touch ID / Face ID Integration"
echo
if [[ ! -s "$KEY" ]]; then
    echo "No enrolled iPad biometric key found yet."
    echo "Connect your iPad over USB-C, open Controls > More > Enroll Touch ID / Face ID Key, then run this again."
    echo
    exit 1
fi
echo "macOS will ask for your Mac password once to install the PAM and Lock Screen modules."
sudo bash "$DIR/install-pam.sh" --prebuilt "$DIR"
echo
echo "Done. Re-open the WiredDisplay menu bar panel to see the updated status."
CMD
cat > "$APP/Contents/Resources/TouchID/UninstallTouchID.command" <<'CMD'
#!/bin/bash
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
echo "WiredDisplay — Uninstall Touch ID / Face ID Integration"
echo
echo "macOS will ask for your Mac password once to remove the PAM and Lock Screen modules and restore original rules."
sudo bash "$DIR/uninstall-pam.sh"
echo
echo "Done. Re-open the WiredDisplay menu bar panel to see the updated status."
CMD
chmod +x "$APP/Contents/Resources/TouchID/InstallTouchID.command" "$APP/Contents/Resources/TouchID/UninstallTouchID.command"

# In a git worktree, untracked local profiles live in the main checkout's
# docs/evidence/profiles/. Resolve from git-common-dir so worktree builds never
# silently drop the bundle ID or Camera System Extension (which resets macOS TCC).
PROFILE_DIR="docs/evidence/profiles"
if [[ ! -d "$PROFILE_DIR" ]]; then
  GIT_COMMON_DIR="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  if [[ -n "$GIT_COMMON_DIR" && -d "$GIT_COMMON_DIR/../docs/evidence/profiles" ]]; then
    PROFILE_DIR="$GIT_COMMON_DIR/../docs/evidence/profiles"
  fi
fi
HOST_PROFILE="${HOST_PROFILE:-$PROFILE_DIR/WiredDisplayHost.provisionprofile}"
CAMERA_PROFILE="${CAMERA_PROFILE:-$PROFILE_DIR/WiredDisplayCamera.provisionprofile}"
HOST_BUNDLE_ID="dev.wireddisplay.host"
EXTRA_ENTITLEMENTS=""
if [[ -f "$HOST_PROFILE" && "$IDENTITY" != "-" ]]; then
  HOST_PROF_PLIST="$STAGE/host-profile.plist"
  security cms -D -i "$HOST_PROFILE" > "$HOST_PROF_PLIST" 2>/dev/null
  HOST_APP_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$HOST_PROF_PLIST")"
  HOST_TEAM_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.team-identifier" "$HOST_PROF_PLIST")"
  HOST_BUNDLE_ID="${HOST_APP_ID#${HOST_TEAM_ID}.}"
  cp "$HOST_PROFILE" "$APP/Contents/embedded.provisionprofile"
  EXTRA_ENTITLEMENTS="  <key>com.apple.developer.system-extension.install</key><true/>
  <key>com.apple.application-identifier</key><string>${HOST_APP_ID}</string>
  <key>com.apple.developer.team-identifier</key><string>${HOST_TEAM_ID}</string>
  <key>keychain-access-groups</key><array><string>${HOST_TEAM_ID}.*</string></array>"
  if [[ -f "$CAMERA_PROFILE" ]]; then
    mkdir -p "$APP/Contents/Library/SystemExtensions"
    OUT="$APP/Contents/Library/SystemExtensions" CAMERA_PROFILE="$CAMERA_PROFILE" ./scripts/build-camera-extension.sh >/dev/null
  fi
  if [[ "${WD_AUDIO_DEXT:-0}" == "1" ]]; then
    mkdir -p "$APP/Contents/Library/SystemExtensions"
    dext_rc=0
    OUT="$APP/Contents/Library/SystemExtensions" SIGN_IDENTITY="$IDENTITY" AUDIO_DEXT_PROFILE="${AUDIO_DEXT_PROFILE:-}" ./scripts/build-audio-dext.sh >/dev/null || dext_rc=$?
    if [[ "$dext_rc" -ne 0 ]]; then
      echo "error: WD_AUDIO_DEXT=1 requires the AudioDriverKit .dext and its provisioning profile (build-audio-dext.sh exited $dext_rc)" >&2
      exit "$dext_rc"
    fi
    DEXT_BUNDLE="$APP/Contents/Library/SystemExtensions/app.wireddisplay.host.audio.dext"
    if [[ ! -d "$DEXT_BUNDLE" ]]; then
      echo "error: WD_AUDIO_DEXT=1 was set, but $DEXT_BUNDLE was not produced" >&2
      exit 1
    fi
  fi
elif [[ "${WD_AUDIO_DEXT:-0}" == "1" ]]; then
  echo "error: WD_AUDIO_DEXT=1 requires a signed host build with HOST_PROFILE present ($HOST_PROFILE)" >&2
  exit 2
fi

# CL-014: a Developer ID build pins its own team for in-app updates; other
# builds get none and cannot install updates themselves. Read from the
# signing certificate, so no team ID is written in this repository.
UPDATE_TEAM_ID=""
if [[ "$IDENTITY" != "-" ]]; then
  IDENTITY_LINE="$(security find-identity -v -p codesigning | awk -v id="$IDENTITY" '$2 == id || index($0, "\"" id "\"") {print; exit}')"
  if [[ "$IDENTITY_LINE" == *"Developer ID Application"* ]]; then
    UPDATE_TEAM_ID="$(sed -nE 's/.*\(([A-Z0-9]{8,12})\)".*/\1/p' <<<"$IDENTITY_LINE")"
  fi
fi
UPDATE_TEAM_PLIST=""
[[ -n "$UPDATE_TEAM_ID" ]] && UPDATE_TEAM_PLIST="  <key>WDUpdateTeamID</key><string>${UPDATE_TEAM_ID}</string>"
TELEMETRY_DEFAULT_PLIST=""
[[ "${WD_TELEMETRY_DEFAULT:-0}" == "1" ]] && TELEMETRY_DEFAULT_PLIST="  <key>WDDevMetricsDefault</key><true/>"

if [[ "$HOST_BUNDLE_ID" != "$DRIVER_HOST_BUNDLE_ID" ]]; then
  echo "error: the audio driver was built for a different host bundle ID; the host could not use its own speaker tap (CL-020)." >&2
  exit 1
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${HOST_BUNDLE_ID}</string>
${UPDATE_TEAM_PLIST}
${TELEMETRY_DEFAULT_PLIST}
  <key>CFBundleName</key><string>WiredDisplayHost</string>
  <key>CFBundleDisplayName</key><string>WiredDisplay</string>
  <key>CFBundleExecutable</key><string>WiredDisplayHost</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.5.20</string>
  <key>CFBundleVersion</key><string>37</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>WiredDisplay records the "iPad Speaker" loopback device to send Mac audio to your iPad. It does not record your Mac's own microphone.</string>
  <key>NSSystemExtensionUsageDescription</key>
  <string>WiredDisplay uses System Extensions to make your iPad camera available as a native Mac webcam and to provide the optional virtual audio driver for iPad Speaker and iPad Microphone.</string>
</dict>
</plist>
PLIST

# Hardened runtime blocks audio input unless the app declares it (D-017).
cat > "$STAGE/entitlements.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
${EXTRA_ENTITLEMENTS}
</dict>
</plist>
PLIST

# Extended attributes (provenance, Finder info) make codesign refuse the bundle.
xattr -cr "$APP"
codesign --force --options runtime "$TS_FLAG" --entitlements "$STAGE/entitlements.plist" --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"
echo "built $APP (signed with ${IDENTITY:0:8}…)"
codesign -dr - "$APP" 2>&1 | sed -n 's/^designated => /designated requirement: /p'

# Install into /Applications when writable (required by macOS for System Extensions like
# WiredDisplay Camera), falling back to ~/Applications otherwise.
if [[ -z "${INSTALL_DIR:-}" ]]; then
  if [[ -w "/Applications" ]]; then
    INSTALL_DIR="/Applications"
  else
    INSTALL_DIR="$HOME/Applications"
  fi
fi
mkdir -p "$INSTALL_DIR"
if [[ -f "$INSTALL_DIR/WiredDisplayHost.app/Contents/Info.plist" && "${ALLOW_BUNDLE_ID_CHANGE:-0}" != "1" ]]; then
  EXISTING_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$INSTALL_DIR/WiredDisplayHost.app/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -n "$EXISTING_BUNDLE_ID" && "$EXISTING_BUNDLE_ID" != "$HOST_BUNDLE_ID" ]]; then
    echo "error: refusing to overwrite $INSTALL_DIR/WiredDisplayHost.app ($EXISTING_BUNDLE_ID) with mismatched bundle ID ($HOST_BUNDLE_ID)." >&2
    echo "       This would reset Screen Recording / Accessibility permissions and Keychain pairing." >&2
    echo "       Pass HOST_PROFILE=<path> (or ALLOW_BUNDLE_ID_CHANGE=1 to override)." >&2
    exit 1
  fi
fi
if pgrep -x WiredDisplayHost >/dev/null; then echo "note: WiredDisplayHost is running; quit it before launching the new build"; fi
# Copy and verify next to the installed app first, so a failed copy leaves it in place (CR-043).
STAGED_APP="$INSTALL_DIR/.WiredDisplayHost.installing.app"
rm -rf "$STAGED_APP"
if ! ditto "$APP" "$STAGED_APP" || ! codesign --verify --deep --strict "$STAGED_APP" >/dev/null 2>&1; then
  rm -rf "$STAGED_APP"
  echo "error: could not copy or verify the new app; $INSTALL_DIR/WiredDisplayHost.app is unchanged" >&2
  exit 1
fi
rm -rf "$INSTALL_DIR/WiredDisplayHost.app"
mv "$STAGED_APP" "$INSTALL_DIR/WiredDisplayHost.app"
echo "installed $INSTALL_DIR/WiredDisplayHost.app — run it with: open \"$INSTALL_DIR/WiredDisplayHost.app\""
# Dev metrics on this Mac for every build (P-065): a marker next to the metrics file.
source "$(dirname "$0")/dev-metrics-optin.sh"
if wd_dev_metrics_wanted; then
  mkdir -p "$HOME/Library/Logs"
  touch "$HOME/Library/Logs/WiredDisplayHost.metrics.on"
  echo "dev metrics: on (~/Library/Logs/WiredDisplayHost.metrics.jsonl); scripts/metrics-report.py reads it"
fi
