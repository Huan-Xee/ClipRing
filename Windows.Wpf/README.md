# PasteBack Windows 版

长按 **Ctrl+V** 打开剪贴历史，点按 Ctrl 选择，松开 V 粘贴。Windows 1.1.0 采用 WPF 界面，支持图片缩略图、搜索命中词加粗、跟随系统配色和可调磨玻璃背景。

## 下载与升级

| 系统 | 安装包 |
| --- | --- |
| Windows 10 / 11（Intel 或 AMD 64 位） | [下载 x64 安装包](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x64.exe) |
| Windows 10（32 位） | [下载 x86 安装包](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.1.0/PasteBack-Setup-x86.exe) |

安装包自带 .NET 桌面运行时。升级前请从系统托盘退出旧版，运行安装包后从开始菜单打开 PasteBack。也可以下载便携 ZIP，解压后运行 `PasteBack.exe`。[便携版和 SHA-256 校验文件](https://github.com/Huan-Xee/PasteBack/releases/tag/windows-v1.1.0)

**历史记录**　1.1.0 从启动后的复制开始记录，退出时清空本次历史。升级会保留 1.0.x 的本地历史文件；查看旧记录可使用 [1.0.1 便携版](https://github.com/Huan-Xee/PasteBack/releases/tag/windows-v1.0.1)。两个版本共用单实例标识，切换前请先退出当前版本。

## 选择与搜索

1. 复制几段文字或一张图片，把光标放到要粘贴的位置。
2. 长按 **Ctrl+V** 约 0.4 秒，保持 V 按下，松开后再点按 Ctrl 切换记录。松开 V 粘贴，按 Esc 取消。
3. 要搜索，在列表中按住 V 点一下 F，再松开 V。输入文字或图片文件名，用 ↑ / ↓ 选择结果，按 Enter 粘贴。多个关键词可用空格分隔，结果会加粗显示命中的文字。

## 图片和外观

可以记录截图，也可以从资源管理器复制单个本地 PNG、JPEG、WebP、BMP、GIF 或 TIFF 文件。在编辑器中可粘贴图像，在资源管理器中可粘贴仍存在的源文件。动图和多页图像取第一帧。历史最多 40 条、合计 32 MiB，单条上限为 8 MiB。

右键托盘图标打开「外观设置」，可调节面板背景不透明度、磨玻璃效果及候选项圆角。点击「预览」后，拖动滑块可查看实际效果。点击「保存」立即生效并保留到下次启动。高对比度模式或系统关闭透明效果时，面板使用不透明背景。

## 验证与构建

在 Windows 上安装 .NET 10 SDK，然后从仓库根目录运行：

```powershell
dotnet run --project Windows.Wpf
dotnet run --project Tests/Windows.Wpf.Smoke -c Release
```

安装 Python 3 和 NSIS 3 后，执行 `python Windows.Wpf/packaging/build.py --arch all` 可生成两种架构的自包含程序和安装包，输出在 `dist/windows-wpf/`。

面板布局见 [HistoryWindow.xaml](HistoryWindow.xaml)，按键手势见 [Gesture.cs](Gesture.cs)。Windows 自动验证覆盖剪贴板采集、图片粘贴和高对比度选中态。[构建与验证工作流](../.github/workflows/windows-wpf.yml)
