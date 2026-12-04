# 剪贴环 Windows WPF 开发版

这个版本用 C# 和 WPF 记录文本、截图和复制的图片，最多保留 40 条，退出后清空。图片在历史列表中显示缩略图。长按 Ctrl+V 选中图片后松开 V，即可粘贴到画图或支持图片的富文本编辑器。单条记录上限为 8 MiB，图片解码上限为 16777216 像素。

从资源管理器复制单个本地 PNG、JPEG、WebP、BMP、GIF 或 TIFF 文件时，可以按文件名搜索，在编辑器中粘贴图像，也可在资源管理器中粘贴仍存在的源文件。程序内置 WebP 解码器，支持剪贴板上的 `image/webp` 和 `WebP` 格式。动图及多页图像粘贴到编辑器时取第一帧。图片文字 OCR、其他文件及历史持久化见 [Go 版](../Windows/README.md)。

## 本地开发

在 Windows 上安装 .NET 10 SDK，在仓库根目录运行：

```powershell
dotnet run --project Windows.Wpf
```

两个 Windows 版本共用单实例标识。试用前，请从托盘退出正在运行的剪贴环。复制两段不同的文字，在记事本中长按 Ctrl+V 约 0.4 秒，保持 V 按下，松开再点按 Ctrl 切换记录，最后松开 V 粘贴。按 Esc 可取消，短按 Ctrl+V 粘贴当前剪贴板内容。

面板布局、行模板和选中颜色位于 [HistoryWindow.xaml](HistoryWindow.xaml)。[Gesture.cs](Gesture.cs) 处理按键状态，[Controller.cs](Controller.cs) 连接系统消息、面板和粘贴操作。

右键托盘图标打开「外观设置」，可调节面板背景不透明度、磨玻璃效果及候选项圆角。点击「预览」后，拖动滑块可查看实际效果。点击「保存」立即生效并保留到下次启动。高对比度模式或系统关闭透明效果时，面板使用不透明背景。

要搜索历史，请在面板打开时保持 V 按下，点一下 F，再松开 V。输入关键词后，用 ↑ / ↓ 选择匹配记录，按 Enter 粘贴到原窗口，按 Esc 取消。搜索匹配整段文字，忽略英文大小写，支持用空格分隔多个关键词。结果显示命中词附近的片段，并加粗匹配文字；粘贴时使用完整记录。

## 验证与构建

```powershell
dotnet run --project Tests/Windows.Wpf.Smoke -c Release
dotnet publish Windows.Wpf -c Release -r win-x64 --self-contained true -o dist/windows-wpf/x64
```

运行输出目录中的 `ClipRing.Wpf.exe`。分发时请保留完整输出目录。另有 `--clipboard` 测试模式，在可创建独立窗口站的 Windows 测试机上验证系统剪贴板采集及排除标记。
