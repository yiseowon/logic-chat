# Logic Chat

**Logic Chat**은 자연어로 만든 멜로디를 드래그할 수 있는 MIDI 카드로 표시하는 macOS 앱입니다. Logic Pro 프로젝트를 열고 채팅창에 마디 수, 조성, 분위기나 리듬을 요청하면, 응답과 함께 생성된 클립을 원하는 트랙 위치에 놓을 수 있습니다. 같은 대화에서 앞서 만든 멜로디의 변주를 요청할 수 있습니다.

## 실행 화면

![Logic Chat에서 A minor 신스 멜로디를 요청하고 4마디 MIDI 카드를 생성한 화면](docs/screenshots/logic-chat-midi.jpg)

앱을 단독 실행해 A minor 4마디 멜로디를 생성한 대화 패널입니다. 입력한 프롬프트, Codex 응답, 드래그 가능한 MIDI 카드가 보입니다.

## 주요 기능

| 기능 | 동작 |
| --- | --- |
| Logic Pro 옆 채팅 패널 | 전면에 보이는 Logic Pro 창의 위치와 높이를 따라갑니다. 왼쪽 공간이 좁으면 Logic 창의 왼쪽 가장자리에 겹쳐 표시됩니다. Logic Chat만 실행해도 패널에서 대화할 수 있습니다. |
| 실시간 응답과 중지 | Codex의 답변을 받는 동안 텍스트를 표시합니다. 입력창의 중지 버튼으로 진행 중인 응답을 끊을 수 있습니다. 일반적인 음악 질문에는 텍스트로 답합니다. |
| MIDI 생성과 드래그 | 응답의 음표 데이터를 검증해 단일 트랙 표준 MIDI 파일(`.mid`)로 만듭니다. 카드에는 제목과 마디 수가 표시되며, 우클릭 메뉴에서 파일을 Finder로 열 수 있습니다. |
| 모델과 추론 강도 | 모델 목록과 지원되는 추론 강도를 설치된 Codex CLI에서 읽습니다. 설정을 바꾸면 같은 대화의 다음 메시지부터 적용됩니다. **CLI 기본**은 Codex의 기본 모델과 추론 강도를 사용합니다. |

## 필요 환경

- macOS 14 이상
- Swift 5.9 이상과 macOS SDK가 포함된 개발 도구
- Logic Pro에서 클립을 가져오려면 설치된 Logic Pro와 열려 있는 프로젝트
- ChatGPT 계정으로 로그인한 Codex CLI와 응답을 받기 위한 인터넷 연결

앱은 먼저 `/Applications/ChatGPT.app`에 포함된 CLI를 확인한 뒤 `/opt/homebrew/bin`, `/usr/local/bin`, 실행 환경의 `PATH` 순서로 `codex`를 찾습니다. 터미널에서 `codex`를 실행할 수 있다면 `codex login status`로 로그인 유형을 확인하고, 로그인이 필요하면 `codex login`에서 ChatGPT 계정을 선택하세요.

## 빌드와 실행

```sh
git clone https://github.com/yiseowon/logic-chat.git
cd logic-chat
bash ./build.sh
open "build/Logic Chat.app"
```

빌드 스크립트는 Swift의 release 실행 파일을 `build/Logic Chat.app`에 묶고 로컬 개발용 ad-hoc 서명을 적용합니다. Xcode 대신 Swift와 macOS SDK가 설치된 명령줄 환경에서도 빌드할 수 있습니다.

## Logic Pro에서 사용하기

1. Logic Pro에서 프로젝트를 열고 소프트웨어 악기 트랙을 준비합니다.
2. Logic Chat을 열고 예시 버튼을 누르거나 원하는 멜로디를 입력합니다. 버튼은 입력란을 채우며, Enter 또는 전송 버튼이 요청을 보냅니다.
3. 응답 아래 MIDI 카드를 Logic Pro 트랙 영역의 원하는 마디로 드래그합니다. 카드에서 **Finder에서 보기**를 선택하면 파일을 직접 보관할 수 있습니다.
4. 변주가 필요하면 같은 채팅에서 바꾸고 싶은 부분을 지정해 새 카드를 생성합니다.

```text
84 BPM, A minor, 4마디 신스 멜로디를 만들어줘.
음을 길게 이어가기보다 중간에 여백을 두고, 마지막은 A4로 마무리해줘.
```

```text
방금 멜로디의 첫 두 마디를 유지하고, 뒤 두 마디는 한 옥타브 위에서 짧게 변주해줘.
```

BPM은 모델에 전달되는 작곡 조건입니다. 드래그용 MIDI는 템포 이벤트 없이 음표 위치와 길이를 담으므로 Logic Pro에서 프로젝트 템포로 재생됩니다. 요청한 BPM으로 들으려면 프로젝트 템포를 맞추세요.

## 구현 구조

| 파일 | 역할 |
| --- | --- |
| [LogicChatApp.swift](Sources/LogicChat/LogicChatApp.swift) | AppKit 패널, SwiftUI 채팅 화면, 대화 상태와 모델 설정, MIDI 카드 |
| [LogicAttachment.swift](Sources/LogicChat/LogicAttachment.swift) | 보이는 Logic Pro 창의 위치 추적, 디스플레이 좌표 변환, 패널 배치 |
| [CodexClient.swift](Sources/LogicChat/CodexClient.swift) | 로컬 Codex App Server 자식 프로세스와 표준 입출력 JSON-RPC 연결, ChatGPT 계정 확인, 모델 조회, 텍스트 스트리밍과 중지 |
| [CompositionResponse.swift](Sources/LogicChat/CompositionResponse.swift) | 모델에 전달하는 작곡 지침과 응답 내 `midi` JSON 블록 해석 |
| [LogicMIDI.swift](Sources/LogicChat/LogicMIDI.swift) | 음표 검증, 480 ticks/quarter-note MIDI 인코딩, 임시 파일과 드래그 항목 생성 |

Codex App Server는 임시 작업 폴더의 읽기 전용 세션으로 실행됩니다. 작곡 요청 텍스트는 로그인한 Codex 서비스로 전송되며, 응답을 해석해 MIDI 파일을 쓰는 단계는 앱에서 수행합니다. 생성 세션은 일회성이고 모델과 추론 강도 선택은 macOS 사용자 기본값에 저장됩니다.

## 확인과 문제 해결

빌드 후 다음 명령으로 로그인된 Codex의 8마디 멜로디 응답을 받아 MIDI로 인코딩하는 경로를 확인할 수 있습니다. 성공하면 마디 수, 음표 수와 MIDI 파일 크기가 터미널에 출력됩니다.

```sh
"./build/Logic Chat.app/Contents/MacOS/LogicChat" --check-codex
```

| 증상 | 확인할 항목 |
| --- | --- |
| 패널이 보이지 않음 | Logic Pro 또는 Logic Chat을 전면에 두고 Logic Pro 프로젝트 창이 화면에 보이는지 확인합니다. |
| Codex에 연결할 수 없음 | 앱이 찾는 위치에 CLI가 있는지, ChatGPT 계정으로 로그인했는지 확인합니다. |
| 모델 목록 로딩 실패 | 입력창 아래 **모델 → 모델 목록 다시 불러오기**를 선택합니다. |
| MIDI 카드가 생성되지 않음 | 마디 수와 조성처럼 구체적인 작곡 조건을 적어 다시 요청합니다. 앱은 읽을 수 있는 음표 응답으로만 카드를 만듭니다. |

## 현재 범위

- 작곡 지침은 4/4박자의 1–32마디 클립을 대상으로 합니다. 앱은 클립마다 단일 MIDI 트랙을 생성하며 악기 음색과 믹싱은 Logic Pro에서 설정합니다.
- Logic 프로젝트 연동은 창 위치 추적과 파일 드래그로 이루어집니다. 트랙, 기존 MIDI 및 프로젝트 템포는 채팅에 전달되지 않습니다. 반주에 맞춘 작곡이 필요하면 조성, 코드 진행, BPM을 프롬프트에 적어 주세요.
- 대화와 카드 참조는 실행 중에 보관됩니다. 이후에도 사용할 MIDI는 Logic Pro 프로젝트에 가져오거나 Finder에서 원하는 폴더로 복사하세요.
