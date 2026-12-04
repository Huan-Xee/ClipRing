# 剪贴环 Windows WPF 开发版

这个版本把文本历史面板迁移到 C# 和 WPF。启动后从剪贴板读取纯文本，最多保留 40 条，退出后清空。图片、文件、搜索、OCR 和历史持久化仍在 [Go 版](../Windows/README.md) 中提供。

## 本地开发

在 Windows 上安装 .NET 10 SDK，在仓库根目录运行：

```powershell
dotnet run --project Windows.Wpf
```

两个 Windows 版本共用单实例标识。试用前，请从托盘退出正在运行的剪贴环。复制两段不同的文字，在记事本中长按 Ctrl+V 约 0.4 秒，保持 V 按下，松开再点按 Ctrl 切换记录，最后松开 V 粘贴。按 Esc 可取消，短按 Ctrl+V 粘贴当前剪贴板内容。

面板布局、行模板和选中颜色位于 [HistoryWindow.xaml](HistoryWindow.xaml)。[Gesture.cs](Gesture.cs) 处理按键状态，[Controller.cs](Controller.cs) 连接系统消息、面板和粘贴操作。

## 验证与构建

```powershell
dotnet run --project Tests/Windows.Wpf.Smoke -c Release
dotnet publish Windows.Wpf -c Release -r win-x64 --self-contained true -o dist/windows-wpf/x64
```

运行输出目录中的 `ClipRing.Wpf.exe`。分发时请保留完整输出目录。另有 `--clipboard` 测试模式，在可创建独立窗口站的 Windows 测试机上验证系统剪贴板采集及排除标记。
