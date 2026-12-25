#!/bin/bash
# Compila Risorse Mac e la mette in ~/Applications. Serve: macOS 13+ e Xcode Command Line Tools (xcode-select --install).
set -e
QUI="$(cd "$(dirname "$0")" && pwd)"; DEST="${DEST:-$HOME/Applications}"; APP="$DEST/Risorse Mac.app"
[ -z "$SOLO_COMPILA" ] && pkill -x RisorseMac || true
mkdir -p "$APP/Contents/MacOS"
T=$(mktemp -d); clang -O2 -Wno-multichar -Wno-four-char-constants -c "$QUI/smc.c" -o "$T/smc.o"
swiftc -O "$QUI/main.swift" "$T/smc.o" -import-objc-header "$QUI/smc.h" -framework IOKit -o "$APP/Contents/MacOS/RisorseMac"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.risorsemac.app</string>
<key>CFBundleName</key><string>Risorse Mac</string>
<key>CFBundleExecutable</key><string>RisorseMac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" >/dev/null 2>&1
[ -n "$SOLO_COMPILA" ] && exit 0
open "$APP"; echo "✓ Fatto. Risorse Mac è nella barra dei menu."
