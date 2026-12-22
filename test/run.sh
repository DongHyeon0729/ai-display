#!/bin/bash
# Checks on this Mac that the AI display still works, for example after a macOS update. Nobody may use the Mac for about a minute.
here=$(cd "$(dirname "$0")/.." && pwd)
out=$here/.build/test
app=$out/AIDisplayTest.app
mkdir -p "$app/Contents/MacOS"
swiftc -suppress-warnings -o "$out/test" -import-objc-header "$here/src/system.h" -F/System/Library/PrivateFrameworks -framework SkyLight "$here/test/test.swift" || exit 1
cp "$out/test" "$app/Contents/MacOS/AIDisplayTest"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.ai-display.test</string>
<key>CFBundleName</key><string>AIDisplayTest</string>
<key>CFBundleExecutable</key><string>AIDisplayTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
P
exec "$out/test" "$app" "$here/ai-display" "$@"
