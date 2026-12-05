# PasteBack

**简体中文** · [English](README.en.md)

刚复制完地址，又复制了一段消息。轮到填写地址时，要回到哪个窗口重新找？用 PasteBack，把光标留在输入框里，长按平时用来粘贴的快捷键，就能从最近复制的内容中挑一条贴进去。

在 macOS 上长按 `⌘V`，在 Windows 上长按 `Ctrl+V`。想贴最新的一条，像平常一样短按就行。

## 下载

| 系统 | 安装包 |
| --- | --- |
| macOS 13 及以上，Apple 芯片 | [下载 macOS 1.10.0（DMG）](https://github.com/Huan-Xee/PasteBack/releases/download/v1.10.0/PasteBack-1.10.0-arm64.dmg) |
| Windows 10 / 11，Intel 或 AMD 64 位 | [下载 Windows 1.1.0（x64）](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x64.exe) |
| Windows 10，32 位 | [下载 Windows 1.1.0（x86）](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x86.exe) |

macOS 版支持简体中文、繁體中文和 English。在菜单栏的 **PasteBack → 设置 → 界面语言** 中切换，即时生效。

## 用 PasteBack 能做什么？

- **连续复制，再逐条粘贴。** 写邮件时，可以先复制收件地址、订单号和一段说明。要填哪一项，就在对应位置长按粘贴快捷键，保持 `V` 按下，点按 `⌘` 或 `Ctrl` 切换记录，松开 `V` 即可粘贴。
- **靠记得的几个字找回内容。** 两个平台都能搜索复制过的文字和图片文件名。macOS 还能在本机识别图片文字：即使截图叫「河岸路线.png」，输入图里的「散步」也能找到它，按回车就能把原图贴入文稿。
- **让常用内容下次还在。** macOS 可以收藏常用片段，并为普通记录设置保留时间。Windows 1.1.0 的历史保留到本次退出，适合在一次工作中来回取用。

## 界面示例

下面这段 macOS 演示展示了从搜索「散步」到把路线图贴进文稿的过程。

![macOS 演示：长按 ⌘V 打开历史，搜索图片中的「散步」，把路线图粘贴进文稿](docs/images/macos-demo.gif)

| 界面 | 浅色 | 深色 |
| --- | --- | --- |
| macOS 搜索 | [<img src="docs/images/macos-search.png" width="390" alt="浅色 macOS 搜索窗口，关键词匹配了截图中的文字">](docs/images/macos-search.png) | [<img src="docs/images/macos-search-dark.png" width="390" alt="深色 macOS 搜索窗口，关键词匹配了截图中的文字">](docs/images/macos-search-dark.png) |
| Windows 历史列表 | [<img src="docs/images/windows-history.png" width="390" alt="浅色 Windows 剪贴历史，选中了路线图">](docs/images/windows-history.png) | [<img src="docs/images/windows-history-dark.png" width="390" alt="深色 Windows 剪贴历史，选中了路线图">](docs/images/windows-history-dark.png) |

**试试搜索**　在历史列表中松开 `⌘` 或 `Ctrl`，保持 `V` 按下，点一下 `F`，再松开 `V`。输入关键词，用 ↑ / ↓ 选中结果，按回车粘贴。

[macOS 使用指南](docs/macos.md) · [Windows 使用指南](Windows.Wpf/README.md)
