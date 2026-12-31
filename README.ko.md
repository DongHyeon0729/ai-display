# AI 작업 화면

[English](README.md) | **한국어**

AI가 여는 창을 내 화면 대신 **AI 전용 가상 모니터**에 표시하는 Mac용 도구입니다.

![왼쪽 내 화면에서는 하던 일을 계속하고, AI의 창은 오른쪽 AI 작업 화면에만 나타난다](docs/overview.ko.svg)

## 설치

AI에게 이렇게 요청하면 됩니다.

```text
https://github.com/DongHyeon0729/ai-display/blob/main/README.ko.md 를 읽고 설치한 뒤, 규칙을 내 전역 지침에 추가해 줘.
```

직접 설치하려면 다음 두 단계를 따릅니다.

### 1. 터미널에서 실행

```sh
curl -fsSL https://raw.githubusercontent.com/DongHyeon0729/ai-display/main/install.sh | bash
```

### 2. AI에게 규칙 알려 주기

아래 내용을 Claude Code는 `~/.claude/CLAUDE.md`에, Codex는 `~/.codex/AGENTS.md`에 추가합니다.

<details>
<summary>규칙 펼치기</summary>

```md
## 화면 지침

AI가 여는 창은 사용자의 화면 대신 가상 모니터에 표시한다. 처음 사용하기 전에 `ai-display`를 실행해 사용법을 확인한다.

- 앱과 파일은 `ai-display open`으로 열고, 사용이 끝나면 `ai-display close`로 종료한다. `open`, `osascript`, 앱 내부의 실행 파일로 열지 않는다. 실패하면 오류의 안내를 따르고, 안내가 없으면 보고한다.
- 스스로 창을 여는 프로그램은 창 없이 실행한다(예: `BROWSER=none`, `--no-open`, headless).
- 직접 연 창만 조작한다. `orca` 명령이 있으면 `orca computer`를 사용하고, `--restore-window`는 사용하지 않는다. `ai-display list`에 없는 앱은 사용자가 가져간 것이므로 조작하지 않는다.
- `ego-browser` 명령이 있으면 웹 페이지와 HTML 파일은 항상 `ai-display browser && ego-browser ...`로 연다.
- 허용, 비밀번호, 로그인, 결제, 데이터 접근이나 전송 동의를 묻는 창에는 응답하지 않는다. `ai-display show`로 사용자의 화면에 표시하고, 무엇을 묻는지 알린 뒤 기다린다. 사용자가 응답하면 `ai-display take`로 다시 가져온다. `ego-browser`의 페이지는 `await task.handOff()`를 호출한 뒤 `ai-display show browser`로 표시한다.
- 사용자가 보여 달라고 요청한 것은 `open`으로 연다. `ai-display off`는 사용자가 요청할 때만 실행한다.
```

</details>

## 사용

평소처럼 AI에게 일을 시키면 됩니다. 가상 모니터는 필요할 때 자동으로 켜지고 꺼집니다.

| 하고 싶은 일 | 방법 |
| --- | --- |
| AI가 연 창 가져오기 | Dock에서 그 앱을 클릭. 그때부터 AI는 조작하지 않습니다. |
| AI가 연 창 목록 보기 | `ai-display list` |
| 가상 모니터 끄기 | `ai-display off` |
| 업데이트 | 설치 명령을 다시 실행 |
| 삭제 | 1. 전역 지침에서 규칙을 삭제<br>2. `ai-display off`를 실행하고, `ai-display list`에 `off`가 표시될 때까지 대기<br>3. `rm -rf ~/.local/share/ai-display ~/.local/bin/ai-display` |

## 필요한 것

| 항목 | 설명 |
| --- | --- |
| macOS 13 이상 | macOS 27.3, Apple Silicon에서만 작동을 확인했습니다. |
| Apple 개발 도구 | 없으면 설치 명령이 안내합니다. |
| [Orca](https://github.com/stablyai/orca) (권장) | AI가 창을 클릭하고 글자를 입력합니다. |
| [ego lite](https://github.com/citrolabs/ego-lite) (선택) | AI가 웹 페이지를 사용합니다. |

> [!WARNING]
> Apple이 공개하지 않은 macOS 기능을 사용하므로, macOS를 업데이트하면 작동하지 않을 수 있습니다. 그때는 [이슈](https://github.com/DongHyeon0729/ai-display/issues)로 알려 주십시오.

주의할 점은 [자세한 안내](docs/details.ko.md)에 있습니다. 라이선스는 [MIT](LICENSE)입니다.
