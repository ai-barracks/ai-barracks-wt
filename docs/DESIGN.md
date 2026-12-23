# 설계

## 지키는 것

- **"승인됨"이라고 하지 않는다.** 앱이 아는 것은 "에이전트가 답을 받았다고 적었다"까지다. 모든 줄에 누가 말했는지 붙인다.
- **답은 대화에서 한다.** 앱은 답을 받지도, 명령을 돌리지도 않는다. "답 머리말 복사"로 어느 질문의 답인지만 알려 준다. 확인을 눌러도 질문은 답이 적힐 때까지 남는다.
- **일하러 갈 때는 CommandCenter로 간다.** "세션으로 가기"가 `aibcc://session?barrack=…&id=…` 링크로 그 세션을 연다. CommandCenter 2.13보다 낮으면 앱만 앞으로 나온다.
- **읽기만 한다.** 앱이 쓰는 것은 본 항목의 목록(`~/Library/Application Support/aibwt/seen.json`)과, 사용자가 "켜기"를 눌렀을 때의 `aib defaults set items on`뿐이다.
- **해석은 aib가 한다.** 앱은 `aib items --all --json`만 읽는다. 세션 파일을 직접 해석하지 않는다.

첫 판에 없는 것: 터미널, 앱 안에서 답하기, 일 만들기·합치기, 모델을 불러 요약하기, "검증 완료" 배지.

## 확인

```bash
./scripts/package-app.sh                         # dist/aibwt-dev.app (번들 ID가 달라 출시판과 기록이 섞이지 않는다)
WatchTower --selftest                              # 화면 뒤의 규칙 (창 없음)
WatchTower --read                                  # 지금 읽히는 것의 수
WatchTower --snapshot out.png [--light] [--open]   # 예시 자료로 화면을 그림
```

## CommandCenter에서 온 코드

`Sources/WatchTower/Support`(명령 실행, 사용자 PATH, aib JSON, 색과 글꼴)는 [ai-barracks-cc](https://github.com/ai-barracks/ai-barracks-cc)에서 복사했다. 한쪽에서 버그를 고치면 다른 쪽도 확인한다.
