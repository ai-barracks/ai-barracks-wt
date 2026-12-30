# 🗼 AI Barracks WatchTower (aibwt)

*목표와 채점 기준을 적어 던지면, 나에게는 결정만 돌아옵니다.*

[AI Barracks](https://github.com/ai-barracks/ai-barracks)(`aib`)의 배럭에서 일감을 맡기는 macOS 앱입니다. Claude나 Codex가 끝까지 진행하고, 사람이 정해야 하는 것만 물어봅니다.

![Task 화면](docs/screenshots/01-task.png)

## 맡기는 법

1. 배럭에서 **New Task**를 누릅니다.
2. **누가**(Claude·Codex), **권한**, **병렬**을 고릅니다.
3. **목표**와 **채점 기준**을 적고 맡깁니다. 기준은 한 줄에 하나씩, 확인할 수 있게 적을수록 좋습니다("빠르다"보다 "2초 안에 열린다").

그다음은 알아서 진행됩니다.

- **질문은 모아서 한 번에**: 에이전트는 질문과 상관없는 일을 모두 끝낸 뒤 멈춥니다. **내 결정**에서 답하면 같은 대화가 이어집니다.
- **채점은 다른 쪽이**: Claude가 한 일은 Codex가, Codex가 한 일은 Claude가 기준마다 결과물을 직접 보고 채점합니다. 못 채우면 근거를 주고 다시 시키고(같은 채점자가 직전에는 채웠다고 본 기준이면 그것도 알립니다. [견주는 규칙](docs/DESIGN.md#직전-회차에는-충족이던-기준)), 세 번 채점해도 못 채우면 더 시킬지 묻습니다. 배럭에 확인 명령(`agent.yaml`의 `check`)이 있으면 함께 돌립니다. 시작 전에도 실패하던 확인 명령이면 세 번씩 되풀이하지 않고, 실패를 알고 끝낼지 묻습니다. 확인할 수 없는 기준은 직접 봐 달라고 합니다.
- **앱을 닫아도 계속됩니다.** 일하는 동안에는 맥이 저절로 잠들지 않습니다(덮개를 닫으면 멈춥니다).
- **한 배럭에서는 한 번에 하나씩** 진행하고, 다른 배럭과는 동시에 진행합니다.

![New Task](docs/screenshots/02-new-task.png)

## 권한

| | 하는 일 | 묻는 것 |
|---|---|---|
| **맡기기** | 배럭 폴더 안에서 만들고 고치고 지우기, 웹 문서 읽기 | 올리기, 커밋, 인터넷을 쓰는 명령, 폴더 밖을 바꾸기, 취향이 갈리는 것 |
| **읽기만** | 조사와 검토. 파일을 바꾸지 않음 | 취향이 갈리는 것 |
| **모두 허용** | 제한 없음. 되돌릴 수 없는 일도 포함 | 취향이 갈리는 것 |

- "맡기기"의 제한은 부탁이 아니라 **샌드박스**입니다. 에이전트는 하려는 명령을 적어 낼 뿐이고, 승인하면 WatchTower가 그 명령만 한 번 실행합니다. 메일이나 메신저 같은 연결 도구(MCP)는 꺼 둡니다.
- 시작하기 전에 폴더를 통째로 복제해 둡니다(APFS라서 바로 끝나고 공간도 거의 쓰지 않습니다). 끝난 일감은 14일 동안 **시작 전으로 되돌리기**를 할 수 있고, 되돌리기 직전 상태도 남겨 둡니다. 이미 올리거나 보낸 것과 git 기록은 되돌리지 못합니다.

## 배럭 화면

Task, 히스토리, 파일, 룰, 위키, 설정. 터미널, git, 스킬은 여기 없습니다. 직접 일할 때는 [CommandCenter](https://github.com/ai-barracks/ai-barracks-cc)를 씁니다. 두 앱은 나란히 설치되고 하나만 써도 됩니다.

## 설치

Apple Silicon Mac, macOS 14 이상이 필요합니다. `aib`로 만든 배럭과, 로그인된 Claude Code나 Codex CLI가 있어야 합니다. 둘 다 있으면 서로 채점합니다.

1. [Releases](https://github.com/ai-barracks/ai-barracks-wt/releases)에서 DMG를 받아 앱을 `/Applications`로 옮깁니다.
2. Apple 공증이 없어서 처음 한 번 격리 속성을 지웁니다.
   ```bash
   xattr -cr "/Applications/AI Barracks WatchTower.app"
   ```

앱에서 진행한 일도 Claude·Codex 구독의 사용 한도에서 빠집니다. 한도에 닿으면 멈추고 알립니다. 풀리는 때를 알면 앱이 그때 이어서 진행하고, 모르면 **이어 하기**를 누르면 됩니다.

## 토큰 사용량

```bash
"/Applications/AI Barracks WatchTower.app/Contents/MacOS/WatchTower" --usage            # 일감마다 일·채점, 모델별
"/Applications/AI Barracks WatchTower.app/Contents/MacOS/WatchTower" --usage --days 7   # 7일 안에 움직인 일감만
"/Applications/AI Barracks WatchTower.app/Contents/MacOS/WatchTower" --usage --json
```

기록을 읽기만 하고 모델을 부르지 않습니다. 합계는 일감 화면에도 보입니다. 지운 일감과 지금 도는 호출은 들어 있지 않습니다. 중지하거나 실패해 사용량을 알리지 못한 호출은 "기록되지 않음"으로 따로 셉니다. [세는 방법](docs/DESIGN.md#토큰-사용량)

## 업데이트

새 버전이 나오면 왼쪽 아래에 **업데이트** 버튼이 뜹니다. 누르면 묻고 나서 앱을 바꾸고 다시 시작합니다.

- 진행 중인 일감은 계속됩니다. 쓰던 글이 있으면 저절로 다시 시작하지 않고, **다시 시작** 버튼을 남겨 둡니다.
- 내려받은 파일을 릴리스의 SHA-256과 맞춰 보고, 같은 앱인지, 서명이 맞는지, 이 맥에서 실행되는지 확인한 뒤에만 바꿉니다. 이전 버전은 `~/Library/Application Support/aibwt/updates/previous/`에 하나 남겨 둡니다.
- 켤 때와 하루에 한 번 GitHub의 최신 릴리스를 확인합니다. 앱 메뉴에서 끄거나 바로 확인할 수 있습니다.

**0.1과 0.2에는 이 기능이 없습니다.** 이번 한 번은 위의 설치 방법대로 바꿔 주세요. 0.1의 "켜기"를 눌렀다면 `aib defaults set items off`로 꺼도 됩니다. 지금은 그 표식을 쓰지 않습니다.

**제거**: 앱을 휴지통에 넣고 `~/Library/Application Support/aibwt/`를 지웁니다. 이 폴더에 일감 기록과 시작 전 복제본이 있습니다.

## 소스에서 빌드

Xcode 없이 Command Line Tools(Swift 6.2)만으로 빌드합니다.

```bash
VARIANT=release ./scripts/package-app.sh   # dist/AI Barracks WatchTower.app
./scripts/make-assets.sh                   # DMG, 앱 안 업데이트용 압축, SHA256SUMS
```

구조와 자체 검사: [docs/DESIGN.md](docs/DESIGN.md). 변경 내역: [CHANGELOG.md](CHANGELOG.md).
