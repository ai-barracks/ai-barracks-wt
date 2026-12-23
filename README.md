# 🗼 AI Barracks WatchTower (aibwt)

*일은 에이전트가 하고, 나는 돌아와서 봅니다.*

[AI Barracks](https://github.com/ai-barracks/ai-barracks)(`aib`)의 배럭들을 감독하는 macOS 앱입니다. 자리를 비웠다 돌아왔을 때 결정할 것과 달라진 것을 한 화면에서 봅니다.

![결정할 것과 달라진 것](docs/screenshots/01-board.png)

1. **결정할 것**: 에이전트가 물었는데 답 기록이 없는 것, 그리고 지금 입력을 기다리는 세션.
2. **마지막 확인 뒤 달라진 것**: 결과, 받은 답, 하지 않기로 한 것, 아직 확인하지 못한 것.
3. **지금**: 열려 있는 세션.

모든 줄에 누가 말했는지 붙습니다(에이전트, aib의 실행, 실시간 상태, 다른 모델). "승인됨"이라고는 하지 않습니다. 앱은 읽기만 하고, 답은 대화에서 합니다.

## CommandCenter와의 관계

| | [CommandCenter](https://github.com/ai-barracks/ai-barracks-cc) | **WatchTower** |
|---|---|---|
| 언제 | 직접 일할 때 | 돌아왔을 때 |
| 무엇을 | 터미널, 에이전트, 문서, 기록 | 결정, 결과, 미확인 |
| 터미널 | 있음 | 없음 |

둘은 나란히 설치되고, 하나만 써도 됩니다. WatchTower의 "세션으로 가기"는 CommandCenter 2.13.0부터 그 세션을 바로 엽니다.

## 설치

Apple Silicon Mac, macOS 14 이상, `aib` **1.17.0 이상**이 필요합니다.

1. `aib update`(또는 `brew upgrade ai-barracks`)로 aib를 올립니다.
2. [Releases](https://github.com/ai-barracks/ai-barracks-wt/releases)에서 DMG를 받아 앱을 `/Applications`로 옮깁니다.
3. Apple 공증이 없어서 처음 한 번 격리 속성을 지웁니다.
   ```bash
   xattr -cr "/Applications/AI Barracks WatchTower.app"
   ```
4. 앱에서 **"켜기"**를 누릅니다(`aib defaults set items on`과 같습니다). 다음 세션부터 에이전트가 질문과 결과에 표식을 답니다. 그 전에는 세션마다 마지막 기록만 보입니다.

앱 안 업데이트는 아직 없습니다.

**제거**: 앱을 휴지통에 넣고 `aib defaults set items off`를 실행합니다. 본 항목의 목록은 `~/Library/Application Support/aibwt/`에 있습니다.

## 실험입니다

30일 동안 써 보고 유지할지 정합니다. 기준은 [aib RFC v1.17](https://github.com/ai-barracks/ai-barracks/blob/main/docs/rfcs/v1.17-items.md) §5에 있습니다.

## 소스에서 빌드

Xcode 없이 Command Line Tools(Swift 6.2)만으로 빌드합니다.

```bash
VARIANT=release ./scripts/package-app.sh   # dist/AI Barracks WatchTower.app
./scripts/make-dmg.sh                      # DMG + SHA-256
```

지키는 것과 자체 검사: [docs/DESIGN.md](docs/DESIGN.md). 변경 내역: [CHANGELOG.md](CHANGELOG.md).
