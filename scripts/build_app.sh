#!/bin/zsh
# Builds dist/Futures AI.app and a DMG. Signs ad hoc: this Mac has no developer certificate.
set -e
cd "${0:A:h}/.."
VERSION=1.0.0
# Runs on Apple and Intel processors.
ARCH=(--arch arm64 --arch x86_64)
swift build -c release $ARCH
BIN=$(swift build -c release $ARCH --show-bin-path)
APP="dist/Futures AI.app"
rm -rf "$APP" dist/icon.iconset; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/FuturesAI" "$BIN/futures-mcp" "$BIN/futures-cli" "$APP/Contents/MacOS/"
strip -S -x "$APP"/Contents/MacOS/*
swift scripts/icon.swift dist/icon.iconset && iconutil -c icns dist/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"; rm -rf dist/icon.iconset
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.futures-ai.app</string>
<key>CFBundleName</key><string>Futures AI</string>
<key>CFBundleDisplayName</key><string>Futures AI</string>
<key>CFBundleExecutable</key><string>FuturesAI</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>ar</string>
<key>CFBundleLocalizations</key><array><string>ar</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
for b in futures-mcp futures-cli; do codesign --force --options runtime -s - "$APP/Contents/MacOS/$b"; done
codesign --force --options runtime -s - "$APP"; codesign --verify --strict --deep "$APP"
S=$(mktemp -d); cp -R "$APP" "$S/"; ln -s /Applications "$S/Applications"; [ -f docs/GUIDE-AR.md ] && cp docs/GUIDE-AR.md "$S/الدليل.md"; cp docs/INSTALL-AR.txt "$S/اقرأني أولاً.txt"
rm -f "dist/FuturesAI-$VERSION.dmg"; hdiutil create -quiet -volname "Futures AI" -srcfolder "$S" -format UDZO "dist/FuturesAI-$VERSION.dmg"; rm -rf "$S"
echo "$APP"; ls -lh dist
