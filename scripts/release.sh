#!/bin/zsh
# 배포용 빌드: 유니버설 바이너리 → Developer ID 서명 → DMG → 공증 → 스테이플
#
# 사용법:  scripts/release.sh 0.2.0
#
# 준비 (한 번만):
#   1. Developer ID Application 인증서를 키체인에 설치 (Xcode ▸ 설정 ▸ Accounts ▸ Manage Certificates ▸ +)
#   2. 공증 자격 증명을 키체인 프로필로 저장:
#        xcrun notarytool store-credentials MissionGroup --apple-id <Apple ID> --team-id <팀 ID>
#      (앱 암호는 appleid.apple.com 에서 만든 '앱 전용 암호'를 입력)
#
# 환경변수:
#   SIGN_IDENTITY     Developer ID 인증서 (기본: 키체인에서 자동 탐색)
#   NOTARY_PROFILE    notarytool 키체인 프로필 이름 (기본 MissionGroup)
#   SKIP_NOTARIZE=1   공증 생략 (서명만)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-${VERSION:-}}"
if [[ -z "$VERSION" ]]; then
  echo "사용법: $0 <버전>   예) $0 0.2.0" >&2
  exit 1
fi
NOTARY_PROFILE="${NOTARY_PROFILE:-MissionGroup}"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
if [[ -z "$IDENTITY" ]]; then
  echo "⚠️  Developer ID Application 인증서가 없습니다 → ad-hoc 서명 DMG만 만듭니다 (공증 불가)." >&2
  echo "    받는 사람은 처음 실행 시 시스템 설정 ▸ 개인정보 보호 및 보안 ▸ '그래도 열기'가 필요합니다." >&2
  IDENTITY="-"
  SKIP_NOTARIZE=1
fi

# 1) 앱 빌드 + 서명 (Hardened Runtime)
VERSION="$VERSION" UNIVERSAL=1 HARDENED=1 SIGN_IDENTITY="$IDENTITY" scripts/build-app.sh
APP="build/MissionGroup.app"
codesign --verify --strict --verbose=2 "$APP"

# 2) DMG: 배경 이미지 + 아이콘 배치(앱 → Applications) + 볼륨 아이콘
DMG="build/MissionGroup-$VERSION.dmg"
VOL="MissionGroup $VERSION"
STAGE="$(mktemp -d)"
RW="$STAGE.rw.dmg"
MNT="/Volumes/$VOL"
cleanup() { hdiutil detach "$MNT" -quiet 2>/dev/null || true; rm -rf "$STAGE" "$RW"; }
trap cleanup EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp Resources/dmg-background.tiff "$STAGE/.background/background.tiff"
# Finder는 볼륨을 이름으로 찾으므로 같은 이름의 DMG가 열려 있으면 창 배치가 엉뚱한 곳에 간다 → 먼저 꺼낸다
if [[ -d "/Volumes/$VOL" ]]; then
  hdiutil detach "/Volumes/$VOL" -quiet || { echo "❌ '$VOL' 볼륨이 사용 중입니다. Finder에서 꺼낸 뒤 다시 실행하세요." >&2; exit 1; }
fi
rm -f "$DMG"
hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$RW" >/dev/null
hdiutil attach "$RW" -noautoopen -quiet
[[ -d "$MNT" ]] || { echo "❌ $MNT 에 마운트되지 않았습니다." >&2; exit 1; }
# Finder 창 모양 저장 (.DS_Store). 처음엔 Finder 자동화 허용을 물어볼 수 있다. 실패해도 DMG는 만든다.
osascript <<OSA || echo "⚠️  Finder 창 배치를 못 했습니다 (자동화 권한 확인). 기본 모양으로 계속합니다." >&2
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "MissionGroup.app" of container window to {170, 190}
    set position of item "Applications" of container window to {470, 190}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
# 볼륨 아이콘 (-srcfolder로 넣거나 Finder 배치 전에 넣으면 빠지므로 마지막에 복사)
cp "$APP/Contents/Resources/AppIcon.icns" "$MNT/.VolumeIcon.icns"
SetFile -a C "$MNT"
sync
hdiutil detach "$MNT" -quiet
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
[[ "$IDENTITY" != "-" ]] && codesign --force --sign "$IDENTITY" --timestamp "$DMG"

# 3) 공증 + 스테이플
if [[ "${SKIP_NOTARIZE:-0}" != 1 ]]; then
  echo "공증 제출 중… (보통 1~5분)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

shasum -a 256 "$DMG"
echo "✅ $DMG"
