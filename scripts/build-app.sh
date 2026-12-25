#!/bin/bash
# Builds "dist/Mac Cooler.app", signed ad hoc for use on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release -j 4
bin="$(swift build -c release --show-bin-path)"
app="dist/Mac Cooler.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MacCooler" "$app/Contents/MacOS/MacCooler"
cp -R Localization/*.lproj "$app/Contents/Resources/"
swift scripts/icon.swift .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.maccooler</string>
<key>CFBundleName</key><string>Mac Cooler</string>
<key>CFBundleExecutable</key><string>MacCooler</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Used only to ask Finder to move an app you uninstall to the Trash.</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "$app"
