# 云海去水印 · Windows 使用说明

适用于 Windows 10 / Windows 11。如果你是第一次使用，请先看完「第一次打开」和「杀毒软件提示」两节。

## 1. 下载哪个文件

到本仓库的 **Releases** 页面下载：

| 文件 | 适用 |
| --- | --- |
| `yunhai-watermark-remover-windows-x64.exe` | 绝大多数 Windows 电脑（Intel / AMD 处理器） |
| `yunhai-watermark-remover-windows-arm64.exe` | ARM 处理器的 Windows，例如骁龙笔记本、Apple 芯片 Mac 上 Parallels 虚拟机里的 Windows |

不知道自己是哪种：打开「设置 → 系统 → 系统信息」，看「系统类型」。写着「基于 x64 的处理器」选 x64；写着「基于 ARM 的处理器」选 arm64。

程序是单个 exe，不用安装，双击即可运行。可以放在任意文件夹。

## 2. 第一次打开：「Windows 已保护你的电脑」

本程序**没有购买数字签名**（个人开源项目，签名证书需要付费）。所以从网上下载后第一次打开，Windows 的 SmartScreen 可能会弹出蓝色窗口「Windows 已保护你的电脑」。这是 Windows 对所有未签名程序的统一提示，并不代表检测到了病毒。

处理方法：

1. 点窗口里的「**更多信息**」
2. 点出现的「**仍要运行**」按钮

之后再打开同一个文件，一般就不会再提示。

## 3. 「智能应用控制」直接拦截

Windows 11 有一个「智能应用控制」（Smart App Control）功能。它只在**全新安装**的 Windows 11 上可能处于开启状态，开启时会直接阻止未签名的程序，而且**没有**「仍要运行」按钮。

如果遇到这种情况，只能关闭它才能运行本程序：

「Windows 安全中心 → 应用和浏览器控制 → 智能应用控制设置 → 关闭」

请注意：智能应用控制**关闭后不能再直接打开**，只有重装或重置 Windows 才能重新开启。是否关闭请自行决定。大多数电脑这个功能本来就是关闭的，不受影响。

## 4. 杀毒软件提示

本程序内置了开源下载工具 [yt-dlp](https://github.com/yt-dlp/yt-dlp)（用于 TikTok 和其他网站），第一次使用时会把它释放到 `%LOCALAPPDATA%\云海去水印\yt-dlp\`；解析其他网站时还会把内置的 ffmpeg（开源音视频工具，用来合并画面和声音）释放到 `%LOCALAPPDATA%\云海去水印\ffmpeg\`。yt-dlp 是用 PyInstaller 打包的 Python 程序，这类程序**偶尔会被个别杀毒软件误报**，这是 yt-dlp 社区已知的问题。

- 作者在 Windows 11（x64）和 Windows 11 ARM 虚拟机上自测，两个版本都没有出现杀毒软件报警，但不能保证所有杀毒软件、所有版本都不误报。
- 如果被误报，可以在杀毒软件里把上面的文件夹或本程序加入信任 / 排除列表。
- 如果被删除，TikTok 解析会提示「无法启动 yt-dlp」，加入信任后重新打开程序即可（程序会自动重新释放，ffmpeg 同理）。
- 不放心的话，可以核对下载文件的 SHA-256（Releases 页面会写出来）。在 PowerShell 里运行：

```powershell
Get-FileHash .\yunhai-watermark-remover-windows-x64.exe -Algorithm SHA256
```

  也可以自己从源码编译（见 [README](README.md)）。

## 5. 抖音解析需要 WebView2

抖音解析使用 Microsoft Edge WebView2（微软的网页组件）。

- Windows 11 自带，不用管。
- Windows 10 绝大多数也已经随 Edge 浏览器装好。如果没有，程序会提示，按提示到微软官网下载安装「WebView2 运行时」即可：https://go.microsoft.com/fwlink/p/?LinkId=2124703

## 6. 常见问题

**抖音弹出一个网页窗口？**
抖音有时会要求滑块验证。在弹出的窗口里完成滑块，完成后会自动继续，窗口会自动关闭。关闭窗口会取消这次解析。

**TikTok 解析失败、提示网络错误？**
TikTok 在部分地区无法直接访问，需要你自己的网络能打开 tiktok.com。

**能下载抖音、TikTok 以外的网站吗？**
可以尝试。粘贴其他网站（例如 B 站）的链接，程序会用 yt-dlp 尝试解析；画面和声音分开的网站会用内置 ffmpeg 合并成 mp4。只是尝试下载，**不做去水印**；解析不了时会弹出「来源无法解析，解析失败」。B 站国际版链接（带 `/en/`）会自动转换。从海外访问国内网站可能很慢，需要会员的画质也下载不了。

**下载失败，提示「服务器拒绝了下载请求（403）」等？**
界面上显示的是中文原因。原始的英文错误记录在 `%LOCALAPPDATA%\云海去水印\logs\download.log`，反馈问题时可以附上。

**第一次解析 TikTok 比较慢？**
第一次需要释放 yt-dlp，并且 yt-dlp 每次启动要几秒钟，属于正常现象。

**解析时弹出「链接和上一次相同」？**
这次粘贴的链接和上一次解析的一模一样，可能是这次没有复制成功，剪贴板里还是上一条链接。重新复制一次即可；如果确实想再下载同一个视频，点「继续解析」。

**下载成功时的提示音可以关掉吗？**
可以，在设置里取消勾选「下载成功时播放提示音」。

**设置在哪里？**
按 `Ctrl+,`，或点窗口左上角的图标（或右键标题栏）选「设置…」。

**文件名为什么和描述不完全一样？**
Windows 文件名不允许 `\ / : * ? " < > |` 这些字符，程序会换成对应的全角字符。描述太长时文件名会被截断，同时另存一个同名 .txt 保存完整描述（可在设置里关闭）。

## 7. 程序存放的数据 / 如何彻底删除

| 位置 | 内容 |
| --- | --- |
| `%APPDATA%\云海去水印\` | 设置（下载位置、画质等） |
| `%LOCALAPPDATA%\云海去水印\` | 内置浏览器数据（含抖音网页的 cookies）、释放出来的 yt-dlp 和 ffmpeg、下载失败日志 |

彻底删除：删掉 exe，再删掉上面两个文件夹（在资源管理器地址栏输入 `%APPDATA%` 或 `%LOCALAPPDATA%` 回车即可找到）。下载的视频在你设置的下载位置，不会被删除。

## 免责声明 / Disclaimer

**免责声明**

本软件为开源工具，仅供个人学习与研究使用，不得用于任何商业用途。

使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。

本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。

**Disclaimer**

This is open-source software intended solely for personal learning and research. Commercial use is not permitted.

Users must comply with the laws and regulations of their own country or region, as well as the terms of service of the platform the content comes from. All downloaded content remains the property of its original creators. Do not redistribute or otherwise use it without the rights holder's permission.

This software is provided "as is", without warranty of any kind, express or implied. To the maximum extent permitted by applicable law, the developer is not liable for any direct or indirect consequences arising from its use. By using this software, you acknowledge that you have read and agree to this disclaimer.
