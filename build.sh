#!/bin/zsh
# Kompilasi UsageWidget.app ke ~/Applications lalu pasang LaunchAgent supaya nyala saat login.
set -e
cd "$(dirname "$0")"
APP=~/Applications/UsageWidget.app
mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/UsageWidget"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.dreinst.usage-widget</string>
<key>CFBundleName</key><string>UsageWidget</string>
<key>CFBundleExecutable</key><string>UsageWidget</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL
codesign -s - -f "$APP"
PLIST=~/Library/LaunchAgents/com.dreinst.usage-widget.plist
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.dreinst.usage-widget</string>
<key>ProgramArguments</key><array><string>$APP/Contents/MacOS/UsageWidget</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
PL
launchctl bootout gui/$(id -u)/com.dreinst.usage-widget 2>/dev/null || true
sleep 2; launchctl bootstrap gui/$(id -u) "$PLIST"
