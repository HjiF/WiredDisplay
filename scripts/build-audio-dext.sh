#!/usr/bin/env bash
# Builds and signs app.wireddisplay.host.audio.dext (AudioDriverKit System Extension)
# into $OUT (default: build/audio-dext).
# Requires a Developer ID (or Apple Development) signing identity and DriverKit
# provisioning profile. Extracts Team ID and Bundle ID dynamically so no personal
# identifiers are hardcoded.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-${REPO_ROOT}/build/audio-dext}"

PROFILE_DIR="${REPO_ROOT}/docs/evidence/profiles"
if [[ ! -d "${PROFILE_DIR}" ]]; then
    GIT_COMMON_DIR="$(git -C "${REPO_ROOT}" rev-parse --git-common-dir 2>/dev/null || true)"
    if [[ -n "${GIT_COMMON_DIR}" && -d "${GIT_COMMON_DIR}/../docs/evidence/profiles" ]]; then
        PROFILE_DIR="${GIT_COMMON_DIR}/../docs/evidence/profiles"
    fi
fi
# Determine provisioning profile (Dev vs Developer ID).
# Defaults to Development profile for local testing unless Developer ID identity or
# DEXT_SIGN_MODE=release is requested, or AUDIO_DEXT_PROFILE is explicitly provided.
IDENTITY_LINE=""
if [[ -n "${SIGN_IDENTITY:-}" && "${SIGN_IDENTITY}" != "-" ]]; then
    IDENTITY_LINE="$(security find-identity -v -p codesigning | grep -F "${SIGN_IDENTITY}" | head -n 1 || true)"
fi

if [[ -n "${AUDIO_DEXT_PROFILE:-}" ]]; then
    PROFILE="${AUDIO_DEXT_PROFILE}"
elif [[ "${IDENTITY_LINE}" == *"Developer ID Application"* || "${DEXT_SIGN_MODE:-}" == "release" || "${DEXT_SIGN_MODE:-}" == "developer-id" ]]; then
    PROFILE="${PROFILE_DIR}/WiredDisplayAudioDext.provisionprofile"
else
    PROFILE="${PROFILE_DIR}/WiredDisplayAudioDext-Dev.provisionprofile"
fi

if [[ ! -f "${PROFILE}" ]]; then
    echo "note: AudioDriverKit provisioning profile not found at ${PROFILE}; skipping .dext build" >&2
    exit 2
fi

DRIVERKIT_SDK="$(xcrun --sdk driverkit --show-sdk-path)"
IIG="$(xcrun --sdk driverkit --find iig)"
CLANGXX="$(xcrun --sdk driverkit --find clang++)"

PROFILE_PLIST="$(mktemp "${TMPDIR:-/tmp}/wd-dext-prof.XXXXXX.plist")"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wd-dext-stage.XXXXXX")"
trap 'rm -rf "${STAGE}" "${PROFILE_PLIST}"' EXIT

security cms -D -i "${PROFILE}" > "${PROFILE_PLIST}" 2>/dev/null
APP_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "${PROFILE_PLIST}")"
TEAM_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.team-identifier" "${PROFILE_PLIST}")"
BUNDLE_ID="${APP_ID#${TEAM_ID}.}"
VERSION="${VERSION:-$(sed -n 's/.*<key>CFBundleShortVersionString<\/key><string>\(.*\)<\/string>.*/\1/p' "${REPO_ROOT}/scripts/build-host-app.sh")}"
BUILD_NUM="${BUILD_NUM:-$(sed -n 's/.*<key>CFBundleVersion<\/key><string>\(.*\)<\/string>.*/\1/p' "${REPO_ROOT}/scripts/build-host-app.sh")}"

SRC_DIR="${REPO_ROOT}/MacVirtualDevices/AudioDriverKit"
GEN_DIR="${STAGE}/gen"
mkdir -p "${GEN_DIR}"

# Generate IIG headers and implementations for every .iig definition.
IIG_IMPLS=()
for IIG_DEF in "${SRC_DIR}"/*.iig; do
    BASE="$(basename "${IIG_DEF}" .iig)"
    "${IIG}" \
        --def "${IIG_DEF}" \
        --header "${GEN_DIR}/${BASE}.h" \
        --impl "${GEN_DIR}/${BASE}.iig.cpp" \
        --deployment-target 23.0 \
        -- \
        -x c++ -std=gnu++20 -D__IIG=1 \
        -isysroot "${DRIVERKIT_SDK}" \
        -F "${DRIVERKIT_SDK}/System/DriverKit/System/Library/Frameworks" \
        -I "${DRIVERKIT_SDK}/System/DriverKit/usr/include" \
        -I "${SRC_DIR}"
    IIG_IMPLS+=("${GEN_DIR}/${BASE}.iig.cpp")
done

EXT="${STAGE}/${BUNDLE_ID}.dext"
mkdir -p "${EXT}"

"${CLANGXX}" \
    -target arm64-apple-driverkit23.0 \
    -isysroot "${DRIVERKIT_SDK}" \
    -std=gnu++20 -O2 -Wall -Wextra -Werror \
    -fblocks \
    -F "${DRIVERKIT_SDK}/System/DriverKit/System/Library/Frameworks" \
    -I "${DRIVERKIT_SDK}/System/DriverKit/usr/include" \
    -I "${GEN_DIR}" -I "${SRC_DIR}" \
    -framework DriverKit -framework AudioDriverKit \
    "${IIG_IMPLS[@]}" \
    "${SRC_DIR}/WiredDisplayAudioDriver.cpp" \
    -o "${EXT}/${BUNDLE_ID}"
strip -S "${EXT}/${BUNDLE_ID}"

cp "${PROFILE}" "${EXT}/embedded.provisionprofile"

cat > "${EXT}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>WiredDisplay Audio</string>
  <key>CFBundleExecutable</key><string>${BUNDLE_ID}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>WiredDisplay Audio</string>
  <key>CFBundlePackageType</key><string>DEXT</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array><string>DriverKit</string></array>
  <key>CFBundleVersion</key><string>${BUILD_NUM}</string>
  <key>OSBundleUsageDescription</key>
  <string>WiredDisplay uses this Audio Driver Extension to create virtual iPad audio devices.</string>
  <key>IOKitPersonalities</key>
  <dict>
    <key>WiredDisplayAudioDriver</key>
    <dict>
      <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
      <key>IOClass</key><string>IOUserService</string>
      <key>IOMatchCategory</key><string>WiredDisplayAudioDriver</string>
      <key>IOProviderClass</key><string>IOUserResources</string>
      <key>IOResourceMatch</key><string>IOKit</string>
      <key>IOUserClass</key><string>WiredDisplayAudioDriver</string>
      <key>IOUserServerName</key><string>${BUNDLE_ID}</string>
      <key>IOUserAudioDriverUserClientProperties</key>
      <dict>
        <key>IOClass</key><string>IOUserUserClient</string>
        <key>IOUserClass</key><string>IOUserAudioDriverUserClient</string>
      </dict>
    </dict>
  </dict>
</dict>
</plist>
PLIST

# Only claim the minimal entitlements needed by the .dext (never system-extension.install
# or keychain-access-groups even if present in the provisioning profile).
cat > "${STAGE}/entitlements.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.driverkit</key><true/>
  <key>com.apple.developer.driverkit.family.audio</key><true/>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.application-identifier</key><string>${APP_ID}</string>
  <key>com.apple.developer.team-identifier</key><string>${TEAM_ID}</string>
</dict>
</plist>
PLIST

# Classify profile kind: Development profiles carry ProvisionedDevices; Developer ID profiles do not.
if /usr/libexec/PlistBuddy -c "Print :ProvisionedDevices" "${PROFILE_PLIST}" >/dev/null 2>&1; then
    PROFILE_KIND="dev"
    REQUIRED_CERT="Apple Development"
else
    PROFILE_KIND="developer-id"
    REQUIRED_CERT="Developer ID Application"
fi

# Extract SHA-1 fingerprints of every certificate authorized by this provisioning profile.
ALLOWED_HASHES="$(python3 - "${PROFILE_PLIST}" <<'PY'
import hashlib, plistlib, sys
with open(sys.argv[1], "rb") as f:
    p = plistlib.load(f)
for cert in p.get("DeveloperCertificates", []):
    print(hashlib.sha1(cert).hexdigest().upper())
PY
)"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    IDENTITY="${SIGN_IDENTITY}"
else
    IDENTITY=""
    while read -r hash; do
        [[ -z "${hash}" ]] && continue
        if security find-identity -v -p codesigning | grep -F "${hash}" | grep -qF "${REQUIRED_CERT}"; then
            IDENTITY="${hash}"
            break
        fi
    done <<< "${ALLOWED_HASHES}"
fi
if [[ -z "${IDENTITY}" || "${IDENTITY}" == "-" ]]; then
    echo "error: AudioDriverKit .dext (${PROFILE_KIND} profile) requires a matching ${REQUIRED_CERT} certificate authorized by $(basename "${PROFILE}")" >&2
    exit 1
fi

MATCHED_LINE="$(security find-identity -v -p codesigning | grep -F "${IDENTITY}" | head -n 1 || true)"
if [[ -z "${MATCHED_LINE}" || "${MATCHED_LINE}" != *"${REQUIRED_CERT}"* ]]; then
    echo "error: signing identity mismatch — profile $(basename "${PROFILE}") is ${PROFILE_KIND} (requires ${REQUIRED_CERT}), but SIGN_IDENTITY is not ${REQUIRED_CERT}" >&2
    exit 1
fi
RESOLVED_HASH="$(awk '{print $2}' <<< "${MATCHED_LINE}")"
if ! grep -qxF "${RESOLVED_HASH}" <<< "${ALLOWED_HASHES}"; then
    echo "error: signing identity is not authorized by profile $(basename "${PROFILE}")" >&2
    exit 1
fi

xattr -cr "${EXT}"
codesign --force --options runtime --timestamp --entitlements "${STAGE}/entitlements.plist" --sign "${IDENTITY}" "${EXT}"
codesign --verify --strict "${EXT}"

mkdir -p "${OUT}"
rm -rf "${OUT}/${BUNDLE_ID}.dext"
ditto "${EXT}" "${OUT}/${BUNDLE_ID}.dext"
echo "built ${OUT}/${BUNDLE_ID}.dext (${PROFILE_KIND}, signed with ${IDENTITY:0:8}…)"
