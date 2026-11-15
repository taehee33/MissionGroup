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

# 2) DMG (앱 + 응용 프로그램 바로가기)
DMG="build/MissionGroup-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "MissionGroup $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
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
