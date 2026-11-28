# 云海去水印 · Windows 版

功能和界面与 Mac 版一致（Mac 版代码在仓库根目录，两者互不影响）。用 .NET 10 + WPF 重写，支持 Windows 10 / Windows 11。

## 下载哪个

| 文件 | 适用 |
| --- | --- |
| `yunhai-watermark-remover-windows-x64.exe` | 普通的 Windows 电脑（Intel / AMD 处理器） |
| `yunhai-watermark-remover-windows-arm64.exe` | ARM 版 Windows，例如 Apple 芯片 Mac 上 Parallels 虚拟机里的 Win11 |

从本仓库的 Releases 页面下载。单个 exe，不用安装，双击即可运行。设置保存在 `%APPDATA%\云海去水印\`，内置浏览器数据和 yt-dlp 释放在 `%LOCALAPPDATA%\云海去水印\`。

## 和 Mac 版的区别（只有系统差异）

- 「在访达中显示」→「在资源管理器中显示」
- 设置窗口：按 `Ctrl+,`，或者点窗口左上角图标（或右键标题栏）→「设置…」（Mac 版在菜单栏）
- 解析快捷键：`Ctrl+Enter`（Mac 版是 `⌘↩`）
- 默认下载位置：系统「下载」文件夹里的 `云海去水印`
- 文件名按 Windows 规则处理：`\ / : * ? " < > |` 换成全角字符；整个路径尽量不超过 259 个字符，放不下时截断并另存 .txt
- 抖音用 Microsoft Edge WebView2（Win11 自带；Win10 一般随 Edge 已安装，缺少时会提示下载地址）
- 「仅下载音频」：直接把视频里的音轨原样拷贝成 .m4a（无损，不重新编码），不需要 ffmpeg

## 第一次打开

exe 没有数字签名，第一次打开可能出现「Windows 已保护你的电脑」、被「智能应用控制」拦截，或被个别杀毒软件误报。处理方法见 **[Windows 使用说明](Windows使用说明.md)**。

## 自己编译

在 macOS 或 Linux（也可以在 Windows 的 Git Bash）上安装 [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)，然后在本文件夹运行：

```bash
./build.sh
```

会自动下载 yt-dlp 的 Windows 版（x64 和 ARM64）并打包进 exe，结果在 `dist/`。

## 免责声明 / Disclaimer

**免责声明**

本软件为开源工具，仅供个人学习与研究使用，不得用于任何商业用途。

使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台（如抖音、TikTok 等）的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。

本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。

**Disclaimer**

This is open-source software intended solely for personal learning and research. Commercial use is not permitted.

Users must comply with the laws and regulations of their own country or region, as well as the terms of service of the platform the content comes from (such as Douyin, TikTok, and others). All downloaded content remains the property of its original creators. Do not redistribute or otherwise use it without the rights holder's permission.

This software is provided "as is", without warranty of any kind, express or implied. To the maximum extent permitted by applicable law, the developer is not liable for any direct or indirect consequences arising from its use. By using this software, you acknowledge that you have read and agree to this disclaimer.

## 许可证

[MIT](../LICENSE)。内置的 [yt-dlp](https://github.com/yt-dlp/yt-dlp) 为 Unlicense（公有领域）。
