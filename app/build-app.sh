#!/bin/bash
# Build LocalWhisperFlow.app from the Swift package (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")"

# The macOS 27 SDK declares @State as a macro whose plugin ships only with Xcode.
# With just the Command Line Tools, build against the newest older SDK instead.
if [ -z "${SDKROOT:-}" ] && ! find "$(xcode-select -p)" -name "libSwiftUIMacros*" 2>/dev/null | grep -q .; then
    OLDER=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX{26,15,14}.*.sdk 2>/dev/null | head -1 || true)
    if [ -n "$OLDER" ]; then export SDKROOT="$OLDER"; echo "▸ using $(basename "$OLDER")"; fi
fi

echo "▸ swift build -c release"
swift build -c release

APP="../LocalWhisperFlow.app"
BIN=".build/release/LocalWhisperFlow"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LocalWhisperFlow"
cp Resources/course.json "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>       <string>LocalWhisperFlow</string>
    <key>CFBundleIdentifier</key>       <string>com.bogdan.localwhisperflow</string>
    <key>CFBundleName</key>             <string>LocalWhisperFlow</string>
    <key>CFBundleDisplayName</key>      <string>LocalWhisperFlow</string>
    <key>CFBundlePackageType</key>      <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.2.1</string>
    <key>CFBundleVersion</key>          <string>2</string>
    <key>LSMinimumSystemVersion</key>   <string>14.0</string>
    <key>LSUIElement</key>              <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>LocalWhisperFlow records your voice locally to transcribe it. Audio never leaves this Mac.</string>
    <key>NSHighResolutionCapable</key>  <true/>
</dict>
</plist>
PLIST

# Sign with the stable self-signed identity ("LocalWhisperFlow Dev" in the
# login keychain) so TCC grants (Accessibility, Microphone) survive rebuilds.
# Falls back to ad-hoc if the cert is missing.
if security find-identity -p codesigning -v | grep -q "LocalWhisperFlow Dev"; then
    codesign --force -s "LocalWhisperFlow Dev" "$APP"  # no --deep: app has no nested code (--deep hangs for minutes)
else
    echo "⚠ 'LocalWhisperFlow Dev' cert not found — ad-hoc signing (permissions reset each rebuild)"
    codesign --force -s - "$APP"
fi

echo "✓ Built $(cd .. && pwd)/LocalWhisperFlow.app"

# Deploy to /Applications (canonical install — Spotlight-launchable).
if [ -d /Applications/LocalWhisperFlow.app ]; then
    pkill -f "LocalWhisperFlow.app" 2>/dev/null || true
    rm -rf /Applications/LocalWhisperFlow.app
    cp -R "$APP" /Applications/
    echo "✓ Updated /Applications/LocalWhisperFlow.app"
fi
