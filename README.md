# Logic Chat

Logic Pro 창 왼쪽에 붙는 macOS용 Codex 채팅창입니다. 자연어로 멜로디를 요청하면 Codex가 만든 MIDI 카드를 채팅에 표시합니다.

## 시작하기

macOS 14 이상, Swift 5.9 이상, ChatGPT 계정으로 로그인된 Codex CLI가 필요합니다. ChatGPT macOS 앱에 포함된 Codex CLI도 사용할 수 있습니다.

```sh
bash ./build.sh
open "build/Logic Chat.app"
```

Logic Pro에서 프로젝트를 연 뒤 채팅창에 “lofi한 메인멜로디 8마디 만들어줘”를 입력하세요. 생성된 MIDI 카드를 Logic Pro 트랙 영역의 원하는 마디로 드래그하면 됩니다.

입력창 아래 메뉴에서 모델과 추론 강도를 바꾸면 같은 대화의 다음 메시지부터 적용됩니다. **CLI 기본**을 선택하면 Codex의 기본 모델과 추론 강도로 돌아갑니다.

Logic Chat은 로컬 Codex App Server를 사용합니다. 모델 목록은 설치된 CLI에서 불러옵니다.
