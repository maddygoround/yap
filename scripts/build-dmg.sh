#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/Yap.app"
VOLUME_NAME="yap"
LOCAL_CERT_NAME="Yap Local Dev"

SKIP_APP_BUILD=0
SKIP_FINDER_LAYOUT="${YAP_SKIP_FINDER_LAYOUT:-0}"
OUTPUT_DMG=""

usage() {
  cat <<'EOF'
Usage: scripts/build-dmg.sh [options]

Options:
  --skip-app-build       Reuse existing dist/Yap.app instead of running scripts/bundle-app.sh
  --skip-finder-layout   Skip AppleScript Finder window styling (useful in headless CI)
  --output <path>        Override output .dmg path (default: dist/Yap-<version>-<arch>.dmg)
  -h, --help             Show this help message

Environment variables:
  CODESIGN_IDENTITY        Signing identity (e.g. "Developer ID Application: Name (TEAMID)")
  NOTARY_KEYCHAIN_PROFILE  notarytool keychain profile name; when set, submits, staples, and verifies
  YAP_SKIP_FINDER_LAYOUT   Set to 1 to skip Finder layout styling
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-app-build)
      SKIP_APP_BUILD=1
      shift
      ;;
    --skip-finder-layout)
      SKIP_FINDER_LAYOUT=1
      shift
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "error: --output requires a path" >&2; exit 1; }
      OUTPUT_DMG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$SKIP_APP_BUILD" -eq 0 ]]; then
  "$ROOT_DIR/scripts/bundle-app.sh"
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "error: expected app bundle at $APP_BUNDLE" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/YapApp")"
case "$ARCHS" in
  "arm64")
    ARCH_SLUG="arm64"
    ARCH_LABEL="Apple Silicon"
    ;;
  "x86_64")
    ARCH_SLUG="x86_64"
    ARCH_LABEL="Intel"
    ;;
  *)
    ARCH_SLUG="universal"
    ARCH_LABEL="Universal"
    ;;
esac

if [[ -z "$OUTPUT_DMG" ]]; then
  OUTPUT_DMG="$ROOT_DIR/dist/Yap-${VERSION}-${ARCH_SLUG}.dmg"
fi

mkdir -p "$(dirname "$OUTPUT_DMG")"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/yap-dmg.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
RW_DMG="$WORK_DIR/Yap-rw.dmg"
MOUNT_DIR=""
DEVICE=""

cleanup() {
  if [[ -n "$DEVICE" ]]; then
    hdiutil detach "$DEVICE" -quiet 2>/dev/null || hdiutil detach -force "$DEVICE" -quiet 2>/dev/null || true
  elif [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || hdiutil detach -force "$MOUNT_DIR" -quiet 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGING_DIR/.background"
ditto "$APP_BUNDLE" "$STAGING_DIR/Yap.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "Rendering monochrome DMG background ($ARCH_LABEL)..."
swift "$ROOT_DIR/scripts/generate-dmg-background.swift" \
  "$STAGING_DIR/.background/background.tiff" \
  --arch-label "$ARCH_LABEL"

APP_SIZE_KB="$(du -sk "$STAGING_DIR" | awk '{print $1}')"
IMAGE_SIZE_MB="$(( (APP_SIZE_KB / 1024) + 32 ))"

echo "Creating writable staging image (${IMAGE_SIZE_MB} MB)..."
hdiutil create \
  -srcfolder "$STAGING_DIR" \
  -volname "$VOLUME_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${IMAGE_SIZE_MB}m" \
  "$RW_DMG" >/dev/null

ATTACH_PLIST="$WORK_DIR/attach.plist"
hdiutil attach \
  -readwrite \
  -noverify \
  -noautoopen \
  -plist \
  "$RW_DMG" >"$ATTACH_PLIST"

read -r DEVICE MOUNT_DIR < <(
  python3 - "$ATTACH_PLIST" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
for entity in data.get("system-entities", []):
    mp = entity.get("mount-point")
    if mp:
        print(entity.get("dev-entry", ""), mp, sep="\t")
        sys.exit(0)
sys.exit(1)
PY
)

if [[ -z "$DEVICE" || -z "$MOUNT_DIR" ]]; then
  echo "error: failed to determine mounted DMG device and mount point" >&2
  exit 1
fi

chflags hidden "$MOUNT_DIR/.background" 2>/dev/null || true

if [[ "$SKIP_FINDER_LAYOUT" != "1" ]]; then
  MOUNTED_DISK_NAME="$(basename "$MOUNT_DIR")"
  echo "Configuring Finder layout for volume '$MOUNTED_DISK_NAME'..."
  if ! osascript <<EOF
tell application "Finder"
  tell disk "$MOUNTED_DISK_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {220, 140, 780, 528}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set text size of viewOptions to 12
    set background picture of viewOptions to file ".background:background.tiff"
    set position of item "Yap.app" of container window to {162, 188}
    set position of item "Applications" of container window to {398, 188}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
  then
    echo "Warning: Finder layout styling skipped (GUI session unavailable)." >&2
  fi
fi

if [[ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]]; then
  cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -c icnC "$MOUNT_DIR/.VolumeIcon.icns" || true
    SetFile -a C "$MOUNT_DIR" || true
  fi
fi

rm -rf "$MOUNT_DIR/.fseventsd" "$MOUNT_DIR/.Trashes" 2>/dev/null || true
sync

echo "Detaching staging volume..."
hdiutil detach "$DEVICE" -quiet
DEVICE=""
MOUNT_DIR=""

rm -f "$OUTPUT_DMG" "${OUTPUT_DMG}.sha256"
echo "Compressing read-only UDZO image..."
hdiutil convert "$RW_DMG" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -o "$OUTPUT_DMG" >/dev/null

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  IDENTITY="$CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning | grep -Fq "\"$LOCAL_CERT_NAME\""; then
  IDENTITY="$LOCAL_CERT_NAME"
else
  IDENTITY=""
fi

if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
  echo "Signing $OUTPUT_DMG with identity '$IDENTITY'..."
  DMG_SIGN_ARGS=(--force)
  if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
    DMG_SIGN_ARGS+=(--timestamp)
  fi
  codesign "${DMG_SIGN_ARGS[@]}" -s "$IDENTITY" "$OUTPUT_DMG"
  codesign --verify --verbose=2 "$OUTPUT_DMG"
else
  echo "Note: unsigned local DMG (set CODESIGN_IDENTITY='Developer ID Application: ...' for distribution)."
fi

if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  if [[ "$IDENTITY" != "Developer ID Application:"* ]]; then
    echo "error: NOTARY_KEYCHAIN_PROFILE requires a 'Developer ID Application' CODESIGN_IDENTITY" >&2
    exit 1
  fi
  echo "Submitting $OUTPUT_DMG for Apple notarization (profile: $NOTARY_KEYCHAIN_PROFILE)..."
  xcrun notarytool submit "$OUTPUT_DMG" \
    --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" \
    --wait
  echo "Stapling notarization ticket..."
  xcrun stapler staple "$OUTPUT_DMG"
  xcrun stapler validate "$OUTPUT_DMG"
  spctl -a -t open --context context:primary-signature -v "$OUTPUT_DMG"
fi

echo "Verifying DMG integrity..."
hdiutil verify "$OUTPUT_DMG"

(
  cd "$(dirname "$OUTPUT_DMG")"
  shasum -a 256 "$(basename "$OUTPUT_DMG")" > "$(basename "$OUTPUT_DMG").sha256"
)

DMG_SIZE_HUMAN="$(du -h "$OUTPUT_DMG" | awk '{print $1}')"
SHA256_VALUE="$(awk '{print $1}' "${OUTPUT_DMG}.sha256")"
echo ""
echo "Packaged: $OUTPUT_DMG ($DMG_SIZE_HUMAN)"
echo "SHA-256:  $SHA256_VALUE"
if [[ -z "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  echo "Release notarization command:"
  echo "  CODESIGN_IDENTITY='Developer ID Application: ...' NOTARY_KEYCHAIN_PROFILE='yap-notary' ./scripts/build-dmg.sh"
fi
