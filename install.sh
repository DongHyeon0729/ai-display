#!/bin/bash
# Installs ai-display, or updates it when it is installed.
set -euo pipefail

repository=https://github.com/DongHyeon0729/ai-display
folder=$HOME/.local/share/ai-display
commands=$HOME/.local/bin
command=$commands/ai-display

fail() {
  echo "설치하지 못했습니다. $1" >&2
  exit 1
}

# Lets new terminals and agents find the command.
addToPath() {
  local line='export PATH="$HOME/.local/bin:$PATH"' file=$HOME/.zshenv
  if [ "$(basename "${SHELL:-zsh}")" != zsh ]; then
    echo "$commands 폴더를 셸의 PATH에 추가한 뒤 터미널과 AI를 다시 시작하십시오."
    return
  fi
  # A new zsh reads ~/.zshenv first, and that file can set ZDOTDIR.
  [ -e "$file" ] || file=${ZDOTDIR:-$HOME}/.zshenv
  if ! grep -qxF "$line" "$file" 2> /dev/null; then
    # The file can end without a line break.
    printf '\n%s\n' "$line" >> "$file"
    echo "명령을 찾을 수 있도록 $file 파일에 한 줄을 추가했습니다."
  fi
  echo "터미널과 AI를 다시 시작하십시오."
}

# Nothing runs before the last line, so a download that breaks off does nothing.
install() {
  [ "$(uname)" = Darwin ] || fail "Mac에서만 사용할 수 있습니다."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || fail "macOS 13 이상이 필요합니다."
  if ! xcrun --find swiftc > /dev/null 2>&1; then
    xcode-select --install > /dev/null 2>&1 || true
    fail "Apple 개발 도구가 필요합니다. 화면에 나타난 창에서 설치한 뒤 이 명령을 다시 실행하십시오."
  fi
  if [ -e "$command" ] && [ "$(readlink "$command")" != "$folder/ai-display" ]; then
    fail "다른 방법으로 설치한 $command 파일이 있습니다. 그 파일을 삭제한 뒤 이 명령을 다시 실행하십시오."
  fi

  if [ -d "$folder/.git" ]; then
    git -C "$folder" pull -q --ff-only || fail "$folder 폴더를 업데이트하지 못했습니다."
  else
    git clone -q "$repository" "$folder" || fail "$repository 저장소를 내려받지 못했습니다."
  fi
  # The first run builds the tool.
  "$folder/ai-display" list > /dev/null || fail "위의 오류를 확인하십시오."
  mkdir -p "$commands"
  ln -sfn "$folder/ai-display" "$command"
  echo "설치했습니다: $command"

  if [[ ":$PATH:" != *":$commands:"* ]]; then
    addToPath
  fi
  if [ "$(defaults read com.apple.spaces spans-displays 2> /dev/null)" = 1 ]; then
    echo "시스템 설정의 '데스크탑 및 Dock'에서 '각각의 Spaces가 있는 디스플레이'를 켠 뒤 로그아웃하고 다시 로그인하십시오."
  fi
  echo "다음 단계: AI의 전역 지침에 규칙을 추가하십시오. $repository#2-ai에게-규칙-알려-주기"
}

install
