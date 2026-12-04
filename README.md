# 剪贴环

剪贴环是适用于 Windows 和 macOS 的剪贴板历史工具。长按粘贴快捷键可以取回之前复制的文字、文件或图片，也可以用图片里的文字搜索历史。

| 系统 | 下载安装 |
| --- | --- |
| Windows 11、Windows 10（Intel / AMD，64 位） | [Windows x64 安装包](https://github.com/Huan-Xee/ClipRing/releases/download/windows-v1.0.0/ClipRing-Setup-x64.exe) |
| Windows 10（32 位） | [Windows x86 安装包](https://github.com/Huan-Xee/ClipRing/releases/download/windows-v1.0.0/ClipRing-Setup-x86.exe) |
| macOS 13 或更高版本，Apple 芯片 Mac（ARM64） | [macOS DMG 发布页](https://github.com/Huan-Xee/ClipRing/releases/tag/v1.2.1) |

**Windows 快捷键**：长按 Ctrl+V 打开历史，保持 V 按下，点按 Ctrl 循环选择，松开 V 粘贴。在列表中按住 V 点 F 可搜索文字、文件名和图片中的文字，按回车粘贴。[Windows 使用与构建说明](Windows/README.md)

## macOS 开始使用

1. 从 [GitHub Releases](https://github.com/Huan-Xee/ClipRing/releases/tag/v1.2.1) 下载适用于 Apple 芯片 Mac 的 DMG。双击打开，将「剪贴环.app」拖入「Applications」，然后从「应用程序」启动。
2. 在首次启动窗口点「打开辅助功能设置」，在「隐私与安全性 → 辅助功能」启用剪贴环。回到引导窗口，看到「快捷键已启用」后点「开始使用」。系统询问剪贴板读取权限时，请允许读取；在支持的系统中，可以将此应用的剪贴板读取行为设为「始终允许」。
3. 短按 ⌘C 分别复制几段不同的内容，然后将光标放在粘贴位置。
4. 按住 ⌘V 约 0.4 秒，列表默认选中最新一条。保持 V 不松，松开 ⌘ 后，每点一次 ⌘ 就向下移动一项。在末项再点一次会回到第一项。
5. 松开 V 即可粘贴选中的记录。按 Esc 可取消。菜单栏的叠页图标可打开说明、清空记录或退出应用。

## 搜索内容或图片

长按 ⌘V 打开列表后，松开 ⌘，继续按住 V，点一下 F。搜索框出现后，松开 V，输入复制过的文字、文件名或图片里的文字。例如，复制了一张写有「会议时间」的截图，输入「会议时间」就能查找它。

用 ↑、↓ 选择结果，按回车粘贴到打开历史列表时的应用。选中截图会粘贴图片本身。按 Esc 可关闭搜索。图片文字在本机后台识别，第一次搜索旧图片或刚复制的图片时，结果会随识别完成而更新。

## 历史记录

剪贴环从启动后的下一次复制开始记录，重启后可继续使用已保存的记录。最近 40 条保存在本机的 `~/Library/Application Support/ClipRing/History/`。单条记录上限为 8 MiB，总量上限为 32 MiB。可记录文本、链接、富文本、图片和文件引用。文件粘贴依赖原文件仍在原位置。带有已识别的保密或临时剪贴板标记的记录会自动跳过。

## 粘贴图片

历史列表和搜索结果都会显示图片缩略图。复制来源提供文件名时，图片旁会显示原文件名；直接复制到剪贴板的无名截图会显示为「图片」。

从 Finder 复制一张本地图片后，在支持插入图片的编辑器中长按 ⌘V，选中记录并松开 V，即可插入图片。在 Finder 的文件夹中使用同一条记录，会按文件粘贴。多选文件仍会作为一组文件粘贴。

旧版保存的单张图片如果只有文件引用，需要原文件仍然可访问，才能还原图像。仅含文件名的纯文本记录没有可还原的图像内容。短按 ⌘V 仍会执行当前应用的常规粘贴。

## 构建与测试

安装 Xcode 或兼容的 Swift 工具链（Swift 5.9 或更高版本），在项目目录执行：

```sh
./scripts/build.sh
swift test
```

构建脚本生成适用于本机架构的 `dist/剪贴环.app`。本地默认使用临时签名，二进制更新后，辅助功能开关可能仍然绑定旧版本。此时退出剪贴环，在「系统设置 → 隐私与安全性 → 辅助功能」中用减号移除旧条目，再打开当前应用，从「使用说明与权限」重新申请。看到「快捷键已启用」后点「开始使用」，切回编辑器测试。

如有用于此项目的 Apple 代码签名证书，可在构建时将 `CLIPRING_SIGN_IDENTITY` 设为该证书的名称或指纹。后续构建沿用同一签名身份和应用标识，可让系统在版本间识别该应用。[Apple 关于代码签名与隐私授权的说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)
