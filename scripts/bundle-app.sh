#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/Yap.app"
LIB_PATH="$ROOT_DIR/Vendor/TinyASR/lib/libtinyasr.a"
HEADER_PATH="$ROOT_DIR/Sources/CTinyASR/include/tinyasr.h"
MODELS_DIR="${YAP_MODELS_DIR:-$HOME/Library/Application Support/yap/models}"
REQUIRED_MODELS=("en-es-it-pt.tzf" "silero_vad.onnx")
LOCAL_CERT_NAME="Yap Local Dev"

if [[ ! -f "$LIB_PATH" || ! -f "$HEADER_PATH" ]]; then
  "$ROOT_DIR/scripts/build-tinyasr.sh"
fi

missing_models=0
for model_file in "${REQUIRED_MODELS[@]}"; do
  if [[ ! -f "$MODELS_DIR/$model_file" ]]; then
    missing_models=1
    break
  fi
done

if [[ "$missing_models" -eq 1 ]]; then
  echo "Downloading default TinyASR models into $MODELS_DIR..."
  swift run --package-path "$ROOT_DIR" yap model download --dir "$MODELS_DIR"
fi

echo "Building YapApp (release)..."
swift build --package-path "$ROOT_DIR" -c release --product YapApp
BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --product YapApp --show-bin-path)"
EXECUTABLE="$BIN_DIR/YapApp"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "error: expected built executable at $EXECUTABLE" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/models"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/YapApp"
chmod +x "$APP_BUNDLE/Contents/MacOS/YapApp"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
swift "$ROOT_DIR/scripts/generate-icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

for model_file in "${REQUIRED_MODELS[@]}"; do
  cp "$MODELS_DIR/$model_file" "$APP_BUNDLE/Contents/Resources/models/$model_file"
done

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  IDENTITY="$CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning | grep -Fq "\"$LOCAL_CERT_NAME\""; then
  IDENTITY="$LOCAL_CERT_NAME"
else
  IDENTITY="-"
  echo "Note: '$LOCAL_CERT_NAME' certificate not found; signing ad-hoc (-)."
  echo "Run ./scripts/setup-local-cert.sh once so Accessibility permissions persist across rebuilds."
fi

echo "Signing $APP_BUNDLE with identity '$IDENTITY'..."
CODESIGN_ARGS=(
  --force
  --options runtime
  --entitlements "$ROOT_DIR/Resources/Yap.entitlements"
)
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
  CODESIGN_ARGS+=(--timestamp)
fi
codesign "${CODESIGN_ARGS[@]}" \
  -s "$IDENTITY" \
  "$APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
echo "Bundled and verified $APP_BUNDLE"
