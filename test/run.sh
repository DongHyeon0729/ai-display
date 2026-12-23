#!/bin/bash
# Checks on this Mac that the AI display still works, for example after a macOS update. Nobody may use the Mac for about two minutes.
here=$(cd "$(dirname "$0")/.." && pwd)
out=$here/.build/test
mkdir -p "$out"
swiftc -suppress-warnings -o "$out/test" -import-objc-header "$here/src/system.h" -F/System/Library/PrivateFrameworks -framework SkyLight "$here/test/test.swift" || exit 1
app() { # name, bundle id, more keys
  mkdir -p "$out/$1.app/Contents/MacOS"
  cp "$out/test" "$out/$1.app/Contents/MacOS/AIDisplayTest"
  cat > "$out/$1.app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundleExecutable</key><string>AIDisplayTest</string>
<key>CFBundlePackageType</key><string>APPL</string>$3
</dict></plist>
P
}
app AIDisplayTest local.ai-display.test
app AIDisplayTestDocuments local.ai-display.test.documents '
<key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeRole</key><string>Editor</string><key>NSDocumentClass</key><string>TestDocument</string>
<key>LSItemContentTypes</key><array><string>public.data</string></array></dict></array>'
exec "$out/test" "$out/AIDisplayTest.app" "$out/AIDisplayTestDocuments.app" "$here/ai-display" "$@"
