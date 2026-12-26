#!/bin/zsh
# SwiftPM 릴리스 빌드 → build/MissionGroup.app 번들로 묶고 서명
#
# 환경변수:
#   VERSION        CFBundleShortVersionString (기본: 가장 최근 v태그)
#   BUILD_NUMBER   CFBundleVersion (기본: git 커밋 수)
#   BUNDLE_ID      번들 ID (기본 io.github.taehee33.MissionGroup)
#   UNIVERSAL=1    arm64 + x86_64 유니버설 바이너리로 빌드
#   SIGN_IDENTITY  서명 인증서 (기본: Developer ID Application → Apple Development → ad-hoc 순으로 있는 것)
#   HARDENED=1     Hardened Runtime + 타임스탬프로 서명 (공증용, release.sh가 사용)
set -euo pipefail
cd "$(dirname "$0")/.."

# 기본값: 가장 최근 v태그 (v0.2.0 → 0.2.0). 태그가 없으면 0.1.0
VERSION="${VERSION:-$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
BUNDLE_ID="${BUNDLE_ID:-io.github.taehee33.MissionGroup}"

ARCH_FLAGS=()
[[ "${UNIVERSAL:-0}" == 1 ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)

swift build -c release "${ARCH_FLAGS[@]}"
BIN="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)/MissionGroup"

APP="build/MissionGroup.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MissionGroup"
# 디버그 심볼 제거: 남겨 두면 빌드한 Mac의 경로(/Users/<이름>/…)가 배포 바이너리에 들어간다. 서명 전에 해야 한다.
strip -S "$APP/Contents/MacOS/MissionGroup"
# 아이콘: Icon Composer 문서(Resources/AppIcon.icon)를 Assets.car(macOS 26+ Liquid Glass) + AppIcon.icns(이전 macOS)로 컴파일.
# .icns만 넣으면 macOS 26 이상에서 회색 틀 안에 작게 들어가므로 반드시 actool을 거친다.
if [[ ! -d Resources/AppIcon.icon ]]; then
  echo "❌ Resources/AppIcon.icon 이 없습니다 (Icon Composer로 편집)." >&2
  exit 1
fi
# 경로는 절대 경로로: actool은 떠 있던 백그라운드 프로세스(ibtoold)에 일을 넘기는데, 그 프로세스가 다른 폴더에서
# 시작됐으면 상대 경로를 거기서 찾다가 실패한다.
ACTOOL_LOG="$(mktemp)"
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" --app-icon AppIcon \
  --platform macosx --target-device mac --minimum-deployment-target 14.0 \
  --output-partial-info-plist "$(mktemp)" --output-format human-readable-text >"$ACTOOL_LOG" 2>&1 \
  || { cat "$ACTOOL_LOG" >&2; echo "❌ 아이콘 컴파일 실패" >&2; exit 1; }
[[ -f "$APP/Contents/Resources/Assets.car" && -f "$APP/Contents/Resources/AppIcon.icns" ]] || { echo "❌ 아이콘 컴파일 실패" >&2; exit 1; }

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>MissionGroup</string>
  <key>CFBundleDisplayName</key><string>MissionGroup</string>
  <key>CFBundleExecutable</key><string>MissionGroup</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) taehee33</string>
</dict>
</plist>
PLIST

# 배포판과 같은 Developer ID로 먼저 서명한다. macOS는 서명이 다르면 다른 앱으로 보아, 설치된 앱에 준
# 화면 기록/손쉬운 사용 권한이 적용되지 않고 권한 안내가 다시 뜬다.
# 없으면 Apple Development(재빌드해도 권한 유지), 그것도 없으면 ad-hoc(재빌드마다 권한을 다시 허용해야 함).
IDENTITIES="$(security find-identity -v -p codesigning)"
IDENTITY="${SIGN_IDENTITY:-$(awk '/"Developer ID Application/ && !d {d=$2} /"Apple Development/ && !a {a=$2} END {print d ? d : a}' <<<"$IDENTITIES")}"
SIGN_FLAGS=(--force --sign "${IDENTITY:--}")
[[ "${HARDENED:-0}" == 1 ]] && SIGN_FLAGS+=(--options runtime --timestamp)
codesign "${SIGN_FLAGS[@]}" "$APP"
echo "Built $APP ($VERSION build $BUILD_NUMBER, $BUNDLE_ID)"
