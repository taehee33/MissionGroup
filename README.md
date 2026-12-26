<p align="center"><img src="Resources/AppIcon-1024.png" width="160" alt="MissionGroup 아이콘"></p>

# MissionGroup

**앱별로 창을 묶어 보여 주는 macOS 미션 컨트롤 대체 앱**입니다 (macOS 14 이상, Apple Silicon · Intel).

단축키나 핫코너, 트랙패드 제스처로 열면 열린 창들이 제자리에서 격자로 스르르 모입니다.
같은 앱의 창은 카드 더미 하나로 쌓이고, 더미 위에 마우스를 올리면 부채처럼 펼쳐집니다. 창을 클릭하면 그 창이 정확히 앞으로 옵니다.

![앱별로 묶인 창 보기](docs/overview.jpg)

| 마우스를 올려 펼치기 | 글자를 쳐서 검색 |
| --- | --- |
| ![메모 묶음을 펼친 모습](docs/expanded.jpg) | ![여행으로 검색한 모습](docs/search.jpg) |

<sub>예시 창으로 만든 화면입니다.</sub>

## 설치

1. [최신 릴리스](https://github.com/taehee33/MissionGroup/releases/latest)에서 `MissionGroup-x.y.z.dmg`를 받습니다.
2. DMG를 열고 `MissionGroup`을 `Applications` 폴더로 끌어 놓습니다.
3. 처음 실행하면 아래 두 권한을 허용합니다 (시스템 설정 ▸ 개인정보 보호 및 보안).
   - **화면 및 시스템 오디오 녹음**: 창 썸네일을 그리는 데 필요합니다.
   - **손쉬운 사용**: 클릭한 창을 정확히 앞으로 가져오는 데 필요합니다.

Apple 공증을 받은 앱이라 경고 없이 열립니다. 앱은 Dock이 아니라 **메뉴 막대**에 나타납니다.

## 사용법

| 여는 방법 | 기본값 | 바꾸는 곳 |
| --- | --- | --- |
| 단축키 | ⌥ + ⌘ + ↑ | 설정 ▸ 일반 ▸ 여는 방법 |
| 핫코너 | 꺼짐 (켜면 왼쪽 위) | 설정 ▸ 일반 ▸ 여는 방법 |
| 트랙패드 위로 쓸기 / 아래로 쓸어 닫기 | 꺼짐 (켜면 네 손가락) | 설정 ▸ 일반 ▸ 여는 방법 |

- 같은 모서리나 손가락 수가 시스템 미션 컨트롤에도 지정돼 있으면 둘 다 실행됩니다. 시스템 쪽을 끄거나 다른 것으로 바꿔 주세요.
- 창 보기 화면에서 `esc`를 누르거나 빈 곳을 클릭하면 닫힙니다.
- 묶음에 창이 2개 이상이면 앱 이름 옆에 "창 2개"처럼 개수가 표시됩니다.
- 가장 최근에 쓴 창에는 주황 테두리와 "최근" 표시가 붙습니다. 설정 ▸ 창 보기 ▸ **최근에 쓴 창 표시**에서 끌 수 있습니다.
- 설정 ▸ 일반 ▸ **앱 안의 창 순서**를 "고정"으로 바꾸면(기본값 최근에 쓴 순), 펼친 그룹과 Dock 미리보기에서 창 자리가 바뀌지 않고 끌어서 원하는 순서로 놓을 수 있습니다. 접힌 묶음의 맨 앞은 그대로 최근에 쓴 창입니다.
- 설정 ▸ 창 보기에서 배경(바탕화면·흐리게·어둡게), 그룹 펼침, 애니메이션, 썸네일 화질을 바꿀 수 있습니다.

### 키보드로 고르기

| 키 | 동작 |
| --- | --- |
| 화살표 | 옆 창·그룹으로 이동 (다른 모니터로도 넘어감) |
| `tab` / `⇧tab` | 다음 / 이전으로 순서대로 이동 |
| `return` | 고른 창으로 전환 |
| `스페이스` | 그룹 펼치기 / 접기. 펼친 그룹 안에서는 그 창들 사이를 이동 |
| 글자 입력 | 앱 이름과 창 제목으로 검색. 맞는 창만 하나씩 펼쳐 보여 주고 가장 알맞은 창을 고름 |
| `esc` | 검색어 지우기 → 키보드로 펼친 그룹 접기 → 닫기 |

띄어 쓰면 낱말이 모두 들어 있는 창만 찾습니다 (예: `크롬 메일`).

### 데스크탑 보기

설정 ▸ 창 보기 ▸ **위쪽에 데스크탑 보기**를 켜면(기본값 꺼짐), 창 보기 위쪽에 그 모니터의 데스크탑들이 작게 나타납니다.
지금 데스크탑에는 강조색 테두리가 있고, 다른 데스크탑을 클릭하면 그곳으로 이동합니다.

![창 보기 위쪽의 데스크탑 보기](docs/desktops.jpg)

- 이동할 때 시스템 단축키 "왼쪽/오른쪽 Space로 이동"(기본 ⌃← / ⌃→)을 씁니다. 꺼 두었으면 시스템 설정 ▸ 키보드 ▸ 키보드 단축키 ▸ Mission Control에서 켜 주세요.
- 데스크탑 오른쪽의 빈 화면(**+**)을 누르면 데스크탑이 하나 늘어납니다. 데스크탑에 마우스를 올리면 나오는 **×**를 누르면 지워지고, 그 안의 창은 옆 데스크탑으로 옮겨집니다.
- 창을 다른 데스크탑으로 옮기는 것은 시스템 미션 컨트롤에서 할 수 있습니다.

### Dock 미리보기

설정 ▸ Dock 미리보기에서 켜면(기본값 꺼짐), Dock 아이콘에 마우스를 올렸을 때 그 앱의 창 썸네일이 나타납니다.
썸네일을 클릭하면 그 창이 앞으로 옵니다. 최소화된 창은 흐리게 표시되고, 클릭하면 다시 펼쳐집니다.
열린 창이 없는 실행 중인 앱은 "열린 창 없음" 안내가 나오고, 클릭하면 앱이 열립니다.
그 앱의 창이 2개 이상이면 가장 최근에 쓴 창에 "최근" 표시가 붙고, 설정에서 끌 수 있습니다.
나타나는 속도(즉시·빠르게·보통·느리게 또는 0~1000ms)와 썸네일 크기를 바꿀 수 있습니다.

![Dock 미리보기](docs/dock-preview.jpg)

## 업데이트

하루 한 번 새 버전을 확인하고, 새 버전이 있으면 알려 줍니다 (설정 ▸ 일반에서 끌 수 있음).
메뉴 막대 아이콘 ▸ **업데이트 확인…**으로 바로 확인할 수도 있습니다. 새 DMG의 앱으로 바꾸면 권한은 그대로 유지됩니다.

## 삭제

1. 메뉴 막대 아이콘 ▸ 종료
2. `Applications`에서 `MissionGroup`을 휴지통으로 옮깁니다.
3. 권한과 설정까지 지우려면:
   ```bash
   tccutil reset ScreenCapture io.github.taehee33.MissionGroup
   tccutil reset Accessibility io.github.taehee33.MissionGroup
   defaults delete io.github.taehee33.MissionGroup
   ```

## 알려진 제한

- 지금 화면에 보이는 창만 나옵니다. 다른 데스크탑(Space)에 있는 창이나 최소화된 창은 창 목록에 나오지 않습니다. (다른 데스크탑은 "데스크탑 보기"에서 작게 볼 수 있고, 최소화된 창은 Dock 미리보기에서는 보입니다.)

## 개발

```bash
scripts/build-app.sh && open build/MissionGroup.app
```

- 앱 아이콘: `Resources/AppIcon.icon`을 Icon Composer(Xcode ▸ Open Developer Tool)로 편집합니다. 빌드할 때 `actool`이 자동으로 컴파일합니다.
- DMG 배경: `swift scripts/make-dmg-background.swift .`로 다시 만듭니다.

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
gh release create v0.2.0 build/MissionGroup-0.2.0.dmg --generate-notes
```

`release.sh`는 유니버설 빌드 → Developer ID 서명(Hardened Runtime) → DMG(배경·배치 포함) → 공증 → 스테이플까지 한 번에 진행합니다.
태그는 `v<버전>` 형식이어야 앱의 업데이트 확인이 새 버전을 알아봅니다.

## 저작권

© 2026 taehee33. All rights reserved.

앱은 자유롭게 내려받아 쓸 수 있지만, 소스 코드의 복제·수정·재배포는 허락하지 않습니다.
