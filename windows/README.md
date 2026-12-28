# 云海去水印 · Windows 版

功能和界面与 Mac 版一致（Mac 版代码在仓库根目录，两者互不影响）。用 .NET 10 + WPF 重写，支持 Windows 10 / Windows 11。

主要功能：抖音、快手、TikTok、X、Instagram 无水印下载（X、Instagram 的多图帖子按图集方式下载）；抖音图集（照片、实况图）下载，可「下载全部」或「选择下载…」挑选其中几张，实况图存成同编号的 `.jpg` + `.mp4`；其他网站（如 B 站）的链接用内置 yt-dlp 尝试解析，画面和声音分开时用内置的精简 ffmpeg 合并成 mp4（不转码，不保证去水印），解析不了时弹出「来源无法解析，解析失败」；下载失败时显示中文原因。

## 下载哪个

| 文件 | 适用 |
| --- | --- |
| `yunhai-watermark-remover-windows-x64.exe` | 普通的 Windows 电脑（Intel / AMD 处理器） |
| `yunhai-watermark-remover-windows-arm64.exe` | ARM 版 Windows，例如 Apple 芯片 Mac 上 Parallels 虚拟机里的 Win11 |

从本仓库的 Releases 页面下载。单个 exe，不用安装，双击即可运行。设置保存在 `%APPDATA%\云海去水印\`，内置浏览器数据、yt-dlp 和 ffmpeg 释放在 `%LOCALAPPDATA%\云海去水印\`。主窗口底部的「开源许可证与声明」会把许可证、免责声明和第三方组件声明释放到 `%LOCALAPPDATA%\云海去水印\licenses\` 并在资源管理器中打开。

## 和 Mac 版的区别（只有系统差异）

- 「在访达中显示」→「在资源管理器中显示」
- 下载成功提示音用 Windows 系统自带的提示音（Mac 版是系统的 Glass 音效），设置里同样可以关闭
- 设置窗口：按 `Ctrl+,`，或者点窗口左上角图标（或右键标题栏）→「设置…」（Mac 版在菜单栏）
- 解析快捷键：`Ctrl+Enter`（Mac 版是 `⌘↩`）
- 默认下载位置：系统「下载」文件夹里的 `云海去水印`
- 文件名按 Windows 规则处理：`\ / : * ? " < > |` 换成全角字符；整个路径尽量不超过 259 个字符，放不下时截断并另存 .txt
- 抖音用 Microsoft Edge WebView2（Win11 自带；Win10 一般随 Edge 已安装，缺少时会提示下载地址）
- 「仅下载音频」：抖音、TikTok 直接把视频里的音轨原样拷贝成 .m4a（无损，不重新编码），不用 ffmpeg；其他来源有单独的 m4a 音频时直接下载它
- 内置的 ffmpeg 只有 x64 版：ARM 版 Windows 11 通过系统自带的 x64 模拟运行它（只做合并，耗时很短）
- 下载失败的原始英文错误写在 `%LOCALAPPDATA%\云海去水印\logs\download.log`

## 第一次打开

exe 没有数字签名，第一次打开可能出现「Windows 已保护你的电脑」、被「智能应用控制」拦截，或被个别杀毒软件误报。处理方法见 **[Windows 使用说明](Windows使用说明.md)**。

## 自己编译

在 macOS 或 Linux（也可以在 Windows 的 Git Bash）上安装 [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) 和 mingw-w64（Ubuntu：`apt install mingw-w64`；macOS：`brew install mingw-w64`），然后在本文件夹运行：

```bash
./build.sh
```

会自动下载 yt-dlp 2026.11.23 的 Windows 版（x64 和 ARM64，按 SHA-256 核对），并运行 `scripts/build_ffmpeg_windows.sh` 从官方源码交叉编译精简的 LGPL 版 ffmpeg / ffprobe（x64），一起打包进 exe，结果在 `dist/`。

## 第三方组件

完整的许可证与第三方组件声明见 [../licenses/第三方组件声明.txt](../licenses/第三方组件声明.txt)。

exe 里打包了以下独立程序，第一次用到时释放到 `%LOCALAPPDATA%\云海去水印\`，程序只是以子进程方式调用它们：

- **yt-dlp** 2026.11.23（`yt-dlp\`）：许可证为 [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)（公有领域）。来源：https://github.com/yt-dlp/yt-dlp
- **ffmpeg / ffprobe**（`ffmpeg\`，旁边附 `COPYING.LGPLv2.1.txt`）：版本 9.1，许可证为 LGPL 2.1（全文见 [../licenses/ffmpeg-LGPL-2.1.txt](../licenses/ffmpeg-LGPL-2.1.txt)）。
  - 源码：每个 GitHub Release 的附件里都有对应的源码包 `ffmpeg-9.1.tar.xz`，也可以从官方下载 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz（已核对官方 GPG 签名，SHA-256 `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`）
  - **没有修改 ffmpeg 源码**；未开启 GPL 和 nonfree 组件；用 mingw-w64 静态编译，只依赖 Windows 系统 DLL；configure 参数见 `scripts/build_ffmpeg_windows.sh`。
- **yt-dlp 内部打包的第三方组件**（Python 等）：许可证全文见 [../licenses/yt-dlp-THIRD_PARTY_LICENSES.txt](../licenses/yt-dlp-THIRD_PARTY_LICENSES.txt)。
- **.NET 运行时** 10.0.16（self-contained 打包）：MIT，见 [../licenses/](../licenses/) 里的 dotnet 相关文件。
- **Microsoft WebView2 SDK** 1.0.4370.26：BSD 风格许可证，见 [../licenses/WebView2-SDK-LICENSE.txt](../licenses/WebView2-SDK-LICENSE.txt)。

## 免责声明 / Disclaimer

**免责声明**

本软件为免费的开源工具，供个人学习与研究使用。

使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。

本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。

**Disclaimer**

This is free, open-source software intended for personal learning and research.

Users must comply with the laws and regulations of their own country or region, as well as the terms of service of the platform the content comes from. All downloaded content remains the property of its original creators. Do not redistribute or otherwise use it without the rights holder's permission.

This software is provided "as is", without warranty of any kind, express or implied. To the maximum extent permitted by applicable law, the developer is not liable for any direct or indirect consequences arising from its use. By using this software, you acknowledge that you have read and agree to this disclaimer.

## 许可证

[MIT](../LICENSE)。内置的 [yt-dlp](https://github.com/yt-dlp/yt-dlp) 为 Unlicense（公有领域），内置的 ffmpeg 为 LGPL 2.1，其他第三方组件见上面的「第三方组件」。
