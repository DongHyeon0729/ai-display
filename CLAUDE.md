# Windows stay off the owner's screen

The owner works on this Mac while you do. A window that you open must not appear on their screen or take their keyboard.

- Open an app or a file with `./ai-display open`. It takes the same arguments as macOS `open`, puts the window on a screen only agents use, and prints the process id. If it fails, follow the advice in the error, and report the error when it gives none. Do not use `open`, `osascript`, or an app's own program file instead.
- Run a program that opens windows by itself without them, for example with `BROWSER=none`, `--no-open`, or headless. If it needs its window, open its `.app` with `./ai-display open`. If that is not possible, do not run it, and report that.
- Look, click and type with `orca computer <command> --app pid:<process id>`. Never add `--restore-window`. Do not type into a window that you did not open, and do not close it.
- Use `ego-browser` for web pages, and for HTML files too. Its pages are on no screen. Always run it as `./ai-display browser && ego-browser ...`. The first command starts a closed ego lite without a window. `ego-browser` alone would start it in front of the owner.
- End what you opened with `./ai-display close <process id>`. If `./ai-display list` does not show an app, the owner has taken it, so do not use it either. Run `./ai-display off` only when the owner asks to turn the AI display off.
- While the screen is locked, go on with work that needs no window, and report what is left.

The owner decides about permissions, passwords, sign-ins, payments, and consent to access or send data. When a window asks for one of these, do not answer it. Run `./ai-display show <process id>` to put it on their screen, tell them what it asks, and wait. After they have answered it, take the app back with `./ai-display take <process id>`. For a page in `ego-browser`, call `await task.handOff()` and then run `./ai-display show browser`.

When the owner asks to see something, open it on their screen with `open`.
