#!/bin/zsh
# SwiftPM 릴리스 빌드 → build/MissionGroup.app 번들로 묶고 ad-hoc 서명
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MissionGroup"

APP="build/MissionGroup.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MissionGroup"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.missiongroup</string>
  <key>CFBundleName</key><string>MissionGroup</string>
  <key>CFBundleExecutable</key><string>MissionGroup</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Apple Development 인증서가 있으면 그걸로 서명 → 재빌드해도 화면 기록/손쉬운 사용 권한 유지.
# 없으면 ad-hoc 서명(재빌드마다 권한을 다시 허용해야 함). SIGN_IDENTITY 환경변수로 지정 가능.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP"
