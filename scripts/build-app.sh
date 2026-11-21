#!/usr/bin/env bash
# Builds build/GustyShot.app from source with SwiftPM — no Xcode project needed.
#
#   CONFIG=release|debug        (default release)
#   SANDBOX=1|0                 (default 1; 0 builds a non-sandboxed dev variant)
#   BUNDLE_ID=...               (default dev.gustyshot.GustyShot)
#   SIGN_IDENTITY="..."         (default: "GustyShot Local Signing" if present, else ad-hoc "-")
#
# Signing note: macOS remembers the Screen Recording permission per code signature. An ad-hoc
# signature changes on every build, so macOS will ask again after each rebuild. Run
# `make signing-identity` once to create a local self-signed identity and keep the grant.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
SANDBOX="${SANDBOX:-1}"
BUNDLE_ID="${BUNDLE_ID:-dev.gustyshot.GustyShot}"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP="build/GustyShot.app"

echo "▸ Compiling (${CONFIG})…"
swift build -c "$CONFIG" --product GustyShot
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "▸ Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/GustyShot" "$APP/Contents/MacOS/GustyShot"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
    Support/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# App icon. With Xcode installed, compile the layered Liquid Glass icon (Support/AppIcon.icon,
# editable in Icon Composer) into Assets.car + a matching .icns. Without Xcode, fall back to the
# flat icon drawn by scripts/make-icon.swift.
ACTOOL_DEV_DIR=""
for dir in "${DEVELOPER_DIR:-}" "$(xcode-select -p 2>/dev/null)" /Applications/Xcode.app/Contents/Developer /Applications/Xcode-beta.app/Contents/Developer; do
    if [[ -n "$dir" && -x "$dir/usr/bin/actool" ]]; then ACTOOL_DEV_DIR="$dir"; break; fi
done
if [[ -n "$ACTOOL_DEV_DIR" ]]; then
    echo "▸ Compiling Liquid Glass icon with actool…"
    rm -rf build/icon && mkdir -p build/icon
    DEVELOPER_DIR="$ACTOOL_DEV_DIR" xcrun actool --compile build/icon --platform macosx \
        --minimum-deployment-target 26.0 --app-icon AppIcon \
        --output-partial-info-plist build/icon/partial.plist Support/AppIcon.icon >/dev/null
    cp build/icon/Assets.car "$APP/Contents/Resources/Assets.car"
    cp build/icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
    if [[ ! -f build/AppIcon.icns || scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
        echo "▸ Drawing app icon (install Xcode for the Liquid Glass icon)…"
        rm -rf build/AppIcon.iconset
        swift scripts/make-icon.swift build/AppIcon.iconset >/dev/null
        iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
    fi
    cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

if [[ "$SANDBOX" == "1" ]]; then
    ENTITLEMENTS="Support/GustyShot.entitlements"
else
    ENTITLEMENTS="Support/GustyShot-unsandboxed.entitlements"
fi

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    if security find-identity -p codesigning 2>/dev/null | grep -q "GustyShot Local Signing"; then
        IDENTITY="GustyShot Local Signing"
    else
        IDENTITY="-"
    fi
fi

echo "▸ Signing with identity: $IDENTITY ($( [[ $SANDBOX == 1 ]] && echo sandboxed || echo NOT sandboxed ))"
codesign --force --options runtime --timestamp=none \
    --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "✓ Built $APP"
if [[ "$IDENTITY" == "-" ]]; then
    echo "  (ad-hoc signed — macOS will re-ask for Screen Recording after each rebuild; run 'make signing-identity' to avoid that)"
fi
