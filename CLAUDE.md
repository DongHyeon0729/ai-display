# Windows stay off the owner's screen

The owner works on this Mac while you do. A window that you open must not appear on their screen or take their keyboard.

- Open an app or a file with `./ai-display open`. It takes the same arguments as macOS `open`, puts the window on a screen only agents use, and prints the process id. Do not use `open`, `osascript`, or an app's own program file for this. If it fails, report the error. Do not fall back to `open`.
- Look, click and type with `orca computer <command> --app pid:<process id>`. Never add `--restore-window`.
- Use `ego-browser` for web pages, and for HTML files too. Its pages are on no screen. Run `./ai-display browser` before your first `ego-browser` command. It starts a closed ego lite without a window. `ego-browser` would start it in front of the owner.
- Close what you opened with `kill <process id>`. If `./ai-display list` does not show it any more, the owner has taken it, so leave it open.

The owner decides about permissions, passwords, sign-ins, payments, and consent to access or send data. When a window asks for one of these, do not answer it. Run `./ai-display show <process id>` to put it on their screen, tell them what it asks, and wait. After they have answered it, take the app back with `./ai-display take <process id>`. For a page in `ego-browser`, call `await task.handOff()` and then run `./ai-display show browser`.

When the owner asks to see something, open it on their screen with `open`.
