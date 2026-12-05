# PasteBack

长按 Windows 的 `Ctrl+V` 或 macOS 的 `⌘V`，就能找回之前复制的文字和图片。Windows 支持按文字和图片文件名搜索，macOS 还可以搜截图里的字。

## 下载

| 系统 | 安装包 |
| --- | --- |
| Windows 11、Windows 10（Intel / AMD，64 位） | [Windows 1.1.0 x64 安装包](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x64.exe) |
| Windows 10（32 位） | [Windows 1.1.0 x86 安装包](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x86.exe) |
| macOS 13 或更高版本，Apple 芯片 Mac（ARM64） | [macOS 1.9.2 DMG](https://github.com/Huan-Xee/PasteBack/releases/download/v1.9.2/PasteBack-1.9.2-arm64.dmg) |

## 界面示例

在 macOS 上长按 `⌘V` 打开历史列表，搜索图片里的「散步」，按回车把路线图贴入文稿。

![macOS 操作演示，从剪贴历史中按图片文字找回路线图并粘贴到文稿](docs/images/macos-demo.gif)

| 界面 | 浅色 | 深色 |
| --- | --- | --- |
| Windows 历史列表 | [<img src="docs/images/windows-history.png" width="390" alt="Windows 历史列表（浅色），历史列表选中了河岸散步路线图">](docs/images/windows-history.png) | [<img src="docs/images/windows-history-dark.png" width="390" alt="Windows 历史列表（深色），历史列表选中了河岸散步路线图">](docs/images/windows-history-dark.png) |
| macOS 搜索 | [<img src="docs/images/macos-search.png" width="390" alt="macOS 搜索（浅色），搜索“周末”匹配到路线图中的文字">](docs/images/macos-search.png) | [<img src="docs/images/macos-search-dark.png" width="390" alt="macOS 搜索（深色），搜索“周末”匹配到路线图中的文字">](docs/images/macos-search-dark.png) |

- **选一条粘贴**　长按约 0.4 秒打开历史列表。保持 `V` 按下，点按 `Ctrl` 或 `⌘` 切换记录，松开 `V` 即可粘贴。
- **搜索历史**　在列表中松开 `Ctrl` 或 `⌘`，按住 `V` 点一下 `F`，再松开 `V`。输入关键词，选中结果后按回车粘贴。

[Windows 使用指南](Windows.Wpf/README.md) · [macOS 使用指南](docs/macos.md)
