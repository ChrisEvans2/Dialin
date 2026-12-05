#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

npm run build
swift build --package-path macos -c debug --product FocusOn
BIN_DIR="$(swift build --package-path macos -c debug --show-bin-path)"
APP="$PWD/build/dev/Focus On Dev.app"

# macOS needs an app identity and camera usage description even for a local debug run.
# Keep the development identity separate from the release app and its WebKit data.
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Web"
cp "$BIN_DIR/FocusOn" "$APP/Contents/MacOS/FocusOn.new"
mv -f "$APP/Contents/MacOS/FocusOn.new" "$APP/Contents/MacOS/FocusOn"
cp macos/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.focuson.dev' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Focus On Dev' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Focus On Dev' "$APP/Contents/Info.plist"
# Development runs do not need the generated release icon.
/usr/libexec/PlistBuddy -c 'Delete :CFBundleIconFile' "$APP/Contents/Info.plist"
cp macos/ThirdPartyNotices.txt "$APP/Contents/Resources/ThirdPartyNotices.txt"
rsync -a --delete dist/ "$APP/Contents/Resources/Web/"
rsync -a --delete "$BIN_DIR/FocusOn_FocusOn.bundle/" "$APP/Contents/Resources/FocusOn_FocusOn.bundle/"
rsync -a --delete "$BIN_DIR/FocusOn_FocusCore.bundle/" "$APP/Contents/Resources/FocusOn_FocusCore.bundle/"
codesign --force --sign - --options runtime --entitlements macos/FocusOn.entitlements "$APP"
codesign --verify --strict "$APP"

if [[ "${1:-}" == "--build-only" ]]; then
  echo "Debug app ready: $APP"
else
  echo '开发版已启动；设置中开启「AI 摄像头识别」后开始任务。⌘Q 退出。'
  exec "$APP/Contents/MacOS/FocusOn" "$@"
fi
