# More details

**English** | [한국어](details.ko.md)

The [README](../README.md) covers installation and basic use.

## When it turns on and off

The virtual monitor appears when the AI opens a window. It goes away 10 minutes after the last app that the AI opened has ended.

## Windows that you answer

Windows that ask for permission, a password, a login, or a payment appear on your monitor. So do windows that ask whether to open a file from the internet. The AI does not answer them. It waits for you. When a web page asks for a login, ego lite comes to the front. Click the yellow number at the top right of its window to see that page.

## See a window that the AI opened

Click the icon of the app in the Dock. Its windows move to your monitor, and from then on the app is yours. An app that has just started may not respond. Click it again after a few seconds.

The same happens when macOS hands a file that you opened to an app of the AI. That app moves to your monitor. If the file does not appear, click the app in the Dock.

If you write a new document in an app that you took this way, save it. An unsaved new document is deleted when the Mac restarts.

## Turn it off

Ask your AI to "turn off the virtual monitor", or run `ai-display off` in Terminal. The virtual monitor goes away, and the open windows move to your monitor. Do not remove it any other way. If you force the tool to quit, the apps that the AI opened may not be able to come to the front.

If another AI keeps a window hidden off screen, the tool waits until that window is gone, so that it does not appear on your monitor.

The virtual monitor also goes away at once when all your monitors turn off or the Mac goes to sleep. The apps that the AI opened keep running, and their windows appear on the next monitor of yours that turns on. If you use such a window, the app becomes yours. If you do not, the AI takes it back or ends it.

Run `ai-display list` to see which windows the AI has open now.

## Good to know

- "Displays have separate Spaces" must be on in System Settings, under "Desktop & Dock". It is on by default.
- The pointer can stop for about 0.2 seconds when the virtual monitor turns on or off. That is why it turns on and off only after you have not touched the mouse or keyboard for 3 seconds. If there is no such pause for 1 minute, the AI opens no window and tries again later.
- The virtual monitor does not turn on while your monitors are off. Work that needs a window waits until your monitors are on again.
- Apps that the AI opened also have an icon in the Dock. If an app that you do not know stays there, click it and quit it.
- Files that the AI opened also appear in the recent items of the app and of the Apple menu.
- The AI cannot open editors such as Word, Excel, PowerPoint, Hancom Hangul, and Visual Studio Code. They store unsaved text on their own, and it is not known whether your text is safe when the AI opens a second copy.
- The AI cannot open a second copy of an app that you have open. The only exception is opening a file in a document app such as TextEdit or Preview.
- If you move your own window to the virtual monitor with a keyboard shortcut, it comes straight back to your monitor. If the AI runs outside Orca, the windows of that app on your other desktops come back with it.
- If ego lite is closed, it runs without a window while the AI uses web pages. Click ego lite in the Dock to open its window as usual.
- A screenshot of the whole screen (Cmd+Shift+3) also saves a picture of the virtual monitor.
- A Keynote slideshow can appear on the virtual monitor. Before you present, ask your AI to "turn off the virtual monitor", or run `ai-display off` in Terminal.
- When an app that the AI opened shows an alert, the Dock appears on your monitor for about 1 second.
- If a window that needs your answer is on another desktop, or you are using a full-screen app, your screen switches to the desktop with that window.
- The tool uses parts of macOS that Apple does not document. If an update changes them, the tool stops with an error instead of opening a window. There is one exception. If the part that detects files you open in an app of the AI changes, no error appears, and the file does not appear either.
- After a macOS update, you can check the tool with `~/.local/share/ai-display/test/run.sh --now`. The check needs Orca and ego lite, and nobody may use the Mac for about 2 minutes while it runs.
