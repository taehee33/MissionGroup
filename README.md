# MissionGroup

앱별로 창을 묶어 보여 주는 macOS 미션 컨트롤 대체 앱 (macOS 14 이상).

## 설치

1. [Releases](https://github.com/taehee33/MissionGroup/releases)에서 `MissionGroup-x.y.z.dmg`를 받습니다.
2. DMG를 열고 `MissionGroup`을 `Applications` 폴더로 끌어 놓습니다.
3. 처음 실행하면 **화면 기록**과 **손쉬운 사용** 권한을 허용합니다 (시스템 설정 ▸ 개인정보 보호 및 보안).

## 개발 빌드

```bash
scripts/build-app.sh && open build/MissionGroup.app
```

## 배포

준비 (한 번만):

1. **Developer ID Application** 인증서 설치: Xcode ▸ 설정 ▸ Accounts ▸ 팀 선택 ▸ Manage Certificates ▸ `+` ▸ Developer ID Application
2. 공증 자격 증명 저장 ([appleid.apple.com](https://appleid.apple.com)에서 앱 전용 암호 발급):
   ```bash
   xcrun notarytool store-credentials MissionGroup --apple-id <Apple ID> --team-id <팀 ID>
   ```

릴리스:

```bash
scripts/release.sh 0.2.0
```

유니버설 빌드 → Developer ID 서명(Hardened Runtime) → DMG → 공증 → 스테이플까지 한 번에 진행하고 `build/MissionGroup-0.2.0.dmg`를 만듭니다.
그다음 GitHub 릴리스에 올립니다:

```bash
gh release create v0.2.0 build/MissionGroup-0.2.0.dmg --generate-notes
```
