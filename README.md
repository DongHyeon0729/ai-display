# ai-display

**English** | [한국어](README.ko.md)

A tool for Mac that puts the windows your AI agent opens on **a virtual monitor of its own** instead of your screen.

![You keep working on your screen on the left. The AI's windows appear only on the AI display on the right.](docs/overview.svg)

## Install

Ask your AI agent:

```text
Read the README of https://github.com/DongHyeon0729/ai-display, install it, and add its rules to my global instructions.
```

To install it yourself, follow these two steps.

### 1. Run this in Terminal

```sh
curl -fsSL https://raw.githubusercontent.com/DongHyeon0729/ai-display/main/install.sh | bash
```

### 2. Give your AI the rules

Add the text below to `~/.claude/CLAUDE.md` for Claude Code, or to `~/.codex/AGENTS.md` for Codex.

<details>
<summary>Show the rules</summary>

```md
## Screen rules

Open windows on the virtual monitor, not on the user's screen. Before the first use, run `ai-display` to see its commands.

- Open apps and files with `ai-display open`, and quit them with `ai-display close` when you are done. Do not open them with `open`, `osascript`, or the executable inside an app. If it fails, follow the instructions in the error. If the error has none, report it.
- Run programs that open windows by themselves without a window (for example `BROWSER=none`, `--no-open`, or headless).
- Control only the windows that you opened. If the `orca` command exists, use `orca computer`, and never use `--restore-window`. An app that is not in `ai-display list` was taken by the user, so do not control it.
- If the `ego-browser` command exists, always open web pages and HTML files with `ai-display browser && ego-browser ...`.
- Do not answer windows that ask for permission, a password, a login, a payment, or consent to access or send data. Put them on the user's screen with `ai-display show`, say what they ask, and wait. After the user answers, take the app back with `ai-display take`. For a page in `ego-browser`, call `await task.handOff()` and then run `ai-display show browser`.
- When the user asks to see something, open it with `open`. Run `ai-display off` only when the user asks for it.
```

</details>

## Use

Give your AI work as usual. The virtual monitor turns on and off by itself.

| To do this | Do this |
| --- | --- |
| Take over a window that the AI opened | Click the app in the Dock. From then on, the AI leaves it alone. |
| See which windows the AI opened | `ai-display list` |
| Turn off the virtual monitor | `ai-display off` |
| Update | Run the install command again. |
| Uninstall | 1. Delete the rules from your global instructions.<br>2. Run `ai-display off`, and wait until `ai-display list` shows `off`.<br>3. `rm -rf ~/.local/share/ai-display ~/.local/bin/ai-display` |

## Requirements

| Item | Notes |
| --- | --- |
| macOS 13 or later | Tested only on macOS 27.3 with Apple silicon. |
| Apple's command line developer tools | If they are missing, the install command opens Apple's installer. Run the command again afterwards. |
| [Orca](https://github.com/stablyai/orca) (recommended) | Lets the AI click and type in windows. |
| [ego lite](https://github.com/citrolabs/ego-lite) (optional) | Lets the AI use web pages. |

> [!WARNING]
> This tool uses parts of macOS that Apple does not document, so a macOS update can break it. If that happens, please [open an issue](https://github.com/DongHyeon0729/ai-display/issues).

[More details](docs/details.md) lists what to watch out for. The license is [MIT](LICENSE).
