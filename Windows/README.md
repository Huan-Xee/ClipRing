# PasteBack Windows 1.0.x（Go 版）

Windows 正式版自 1.1.0 起采用 WPF。[下载当前版本并查看使用指南](../Windows.Wpf/README.md)

从任意应用中长按 **Ctrl+V**，在鼠标附近选一条历史记录，松开 **V** 即可粘贴。截图和图片也能按图中文字搜索。复制仍用 **Ctrl+C**，粘贴当前剪贴板只需短按 **Ctrl+V**。

## 下载与安装

在「设置 → 系统 → 关于 → 系统类型」确认系统架构，然后下载对应的安装包。[Windows v1.0.1 发布页](https://github.com/Huan-Xee/PasteBack/releases/tag/windows-v1.0.1)

| Windows 系统 | 安装包 |
| --- | --- |
| Windows 11 或 Windows 10，Intel / AMD 64 位 | [PasteBack-Setup-x64.exe](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.0.1/PasteBack-Setup-x64.exe) |
| Windows 10，32 位 | [PasteBack-Setup-x86.exe](https://github.com/Huan-Xee/PasteBack/releases/download/windows-v1.0.1/PasteBack-Setup-x86.exe) |

双击安装包，完成后从开始菜单启动 PasteBack。应用在当前用户的系统托盘运行，无需管理员权限。全新安装 PasteBack 时，默认目录为 `%LOCALAPPDATA%\Programs\PasteBack`。从旧版「剪贴环」升级时，先从系统托盘退出旧版，再运行安装包。新版沿用原安装目录和本机历史记录。卸载入口在 Windows「设置 → 应用」中。

## 选择与搜索

1. 用 **Ctrl+C** 复制几条文字、图片或文件。
2. 把光标放到目标应用，按住 **Ctrl+V** 约 0.4 秒，列表默认选中最新复制的记录。
3. **保持 V 按下**，松开 Ctrl，再点按 Ctrl 向下切换。经过末项后回到第一项。**松开 V** 会在目标应用粘贴所选记录。
4. 要查找较早的内容，在列表打开、V 仍按住时**点 F**，然后松开 V。输入文本、文件名或图片中的文字，用 **↑ / ↓** 选择结果，**Enter** 粘贴。搜索图片文字后，粘贴的是原图。按 **Esc** 取消。

从资源管理器复制的单张受支持图片，在图片编辑器、富文本编辑器等目标中可按图像粘贴。在资源管理器文件夹中可按文件粘贴。仅接受纯文本的输入框无法插入图片。粘贴文件引用时，需要原文件仍然可访问。

## 本地数据

PasteBack 保留最近 40 条记录，单条内容上限为 8 MiB，总量上限为 32 MiB。历史内容使用 Windows 当前用户的 DPAPI 加密保存在 `%LOCALAPPDATA%\ClipRing\History`，索引保存摘要和复制时间。OCR 引擎和识别模型随程序提供，图片在本机识别，首次使用也无需下载语言包。新图片会在后台建立索引，刚复制后可以先按文件名查找。OCR 模型的来源和校验值见[模型说明](ocrdata/NOTICE.txt)。安装目录中的 `THIRD-PARTY-NOTICES.txt` 包含随程序分发的第三方版权和许可证。

普通权限下运行的程序向管理员权限窗口发送快捷键时，Windows 会限制输入。若只在某个目标里无法粘贴，请先在同权限的普通编辑器中检查。锁屏、UAC 安全桌面与其他用户会话各自独立。

## 从源码构建

准备 Python 3.9 或更高版本、与 [go.mod](go.mod) 匹配的 Go 工具链，以及 NSIS 3。以下命令从仓库根目录执行，可在 Windows、macOS 或 Linux 上交叉构建。首次构建需要下载锁定版本的 Go 依赖和 Windows 资源工具。

```sh
python Windows/build.py --arch all --version 1.0.1
```

安装包生成于 `dist/windows/PasteBack-Setup-x86.exe` 与 `dist/windows/PasteBack-Setup-x64.exe`。对应的独立程序在 `dist/windows/x86/PasteBack.exe`、`dist/windows/x64/PasteBack.exe`。只构建一个架构时，将 `all` 换成 `x86` 或 `x64`。

在 Windows PowerShell 执行单元测试：

```powershell
cd Windows
go test -count=1 -timeout=12m ./...
```

CI 在 Windows Server 2022、2025 的 x64 运行环境中，分别执行原生 x64 程序和 WOW64 下的 x86 程序。它还验证独立程序自检、静默安装、开始菜单快捷方式、安装内容哈希、安装后自检与卸载。专属测试桌面的剪贴板自检由 CI 的 `--self-test` 入口运行。[验证工作流](../.github/workflows/windows.yml) · [GitHub Actions 运行记录](https://github.com/Huan-Xee/PasteBack/actions/workflows/windows.yml)
