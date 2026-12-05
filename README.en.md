# PasteBack

[简体中文](README.md) · **English**

You copy a street address, then a message. When you reach the address field, which window was that address in? With PasteBack, you can leave the cursor where it is, hold your usual paste shortcut, and pick the address from your clipboard history.

Hold `⌘V` on macOS or `Ctrl+V` on Windows. A quick press still pastes the last thing you copied.

## Download

| System | Installer |
| --- | --- |
| macOS 13 or later, Apple silicon | [Download macOS 1.10.0 (DMG)](https://github.com/Huan-Xee/PasteBack/releases/download/v1.10.0/PasteBack-1.10.0-arm64.dmg) |
| Windows 10 or 11, 64-bit Intel or AMD | [Download Windows 1.1.0 (x64)](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x64.exe) |
| Windows 10, 32-bit | [Download Windows 1.1.0 (x86)](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x86.exe) |

On macOS, open **PasteBack → Settings → Language** in the menu bar to switch between English, Simplified Chinese, and Traditional Chinese. The change takes effect immediately.

## What can you do with PasteBack?

- **Copy several things, then paste them in any order.** For an email, copy the address, order number, and delivery instructions first. In each field, hold the paste shortcut, keep `V` down, and tap `⌘` or `Ctrl` to move through the list. Release `V` to paste your selection.
- **Find something by the words you remember.** Both platforms search copied text and image filenames. On macOS, PasteBack also recognizes text inside images on your device. If you remember a word on a map, search for it and press Return to paste the original image into your document.
- **Keep useful snippets handy.** On macOS, you can save favorites and choose how long to keep other entries. On Windows 1.1.0, history lasts for the current session and clears when you quit.

## See it in action

In this macOS demo, typing “散步” (“walk”) finds those words inside a route map. Pressing Return pastes the map into the open document.

![macOS demo showing a clipboard search for text inside a map, followed by pasting the original image](docs/images/macos-demo.gif)

| Interface | Light | Dark |
| --- | --- | --- |
| macOS search | [<img src="docs/images/macos-search.png" width="390" alt="Light macOS search with a match inside a screenshot">](docs/images/macos-search.png) | [<img src="docs/images/macos-search-dark.png" width="390" alt="Dark macOS search with a match inside a screenshot">](docs/images/macos-search-dark.png) |
| Windows history | [<img src="docs/images/windows-history.png" width="390" alt="Light Windows clipboard history with a route map selected">](docs/images/windows-history.png) | [<img src="docs/images/windows-history-dark.png" width="390" alt="Dark Windows clipboard history with a route map selected">](docs/images/windows-history-dark.png) |

**Try a search.** With history open, release `⌘` or `Ctrl`, keep `V` down, tap `F`, then release `V`. Type your keywords, use ↑ / ↓ to select a result, and press Return or Enter to paste.

[macOS guide (Chinese)](docs/macos.md) · [Windows guide (Chinese)](Windows.Wpf/README.md)
