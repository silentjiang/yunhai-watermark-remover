# 云海去水印

一个开源、免费的 macOS / Windows 小工具：粘贴抖音 / 快手 / TikTok / X / Instagram 的分享文字，解析出视频信息，下载**无水印**的原始视频到本地。其他网站的链接（如 B 站）也会尝试解析下载，但不保证去水印。

> 更新日志：[简体中文](CHANGELOG.md) | [English](CHANGELOG.en.md)

> **Windows 版**（Windows 10 / 11，x64 和 ARM64）见 [windows/](windows/README.md)，使用前请看 [Windows 使用说明](windows/Windows使用说明.md)。

## 功能

- 粘贴分享文字（里面带链接即可），自动提取第一个链接并识别平台
  - 抖音：`v.douyin.com`、`douyin.com`、`iesdouyin.com`
  - TikTok：`tiktok.com`、`vm.tiktok.com`、`vt.tiktok.com`
  - 快手：`kuaishou.com`（含 `kuaishou.com/f/…` 分享短链、`v.kuaishou.com`）、`gifshow.com`。不登录，打开手机版作品页取视频地址，最高 1080P；「优先 H.264」时下载 720P H.264。暂不支持快手图集
  - X（Twitter）：`x.com`、`twitter.com` 的帖子链接（`…/status/数字`）。不登录，用网页版游客接口取帖子里的视频和图片：视频下载 mp4 直链（H.264，最高 4K），图片下载原图（`name=orig`）；多图或图片和视频混排的帖子按图集方式下载。敏感内容、受保护账号的帖子需要登录，不支持
  - Instagram：帖子（`/p/…`）、Reels（`/reel/…`）和 `instagram.com/share/…` 分享短链。不登录，用内置 yt-dlp 取数据；视频只在能直接播放的 H.264 / HEVC 里选（Instagram 的更高画质常是 VP9，在「照片」、QuickTime 里可能打不开，所以不选，只有 VP9 时才用），图片下载原图；多图帖子按图集方式下载。快拍、私密账号需要登录，不支持；不登录访问太频繁时 Instagram 会暂时限制
  - 其他网站：交给 yt-dlp 尝试解析；解析不了时弹出「来源无法解析，解析失败」。B 站国际版链接（`bilibili.com/en/video/…`）会自动转成普通链接，并去掉 `share_source` 等分享跟踪参数
  - 没找到链接时也会弹出同样的提示
- 抖音图集（照片、实况图），以及 X、Instagram 的多图帖子（其中的视频存成同编号的 `.mp4`，不另存图片）：「下载全部」把所有无水印图片和实况视频存进以描述命名的文件夹（`01.jpg`、`02.jpg`…，短视频片段存成 `.jpg` + `.mp4`）；只有一张图时直接存成 `描述.jpg`。实况图默认直接存进系统「照片」App，变成可以播放的实况照片，不在下载文件夹留文件（下载前会弹框说明；第一次存入时系统会询问是否允许添加照片，只申请「添加」权限，不读取图库）。在设置里关闭自动存入、没有权限或存入失败时，实况存成同编号的 `.jpg` + `.mov` 放在文件夹里，带苹果的配对标记，两个一起选中拖进「照片」也是一张实况照片。「选择下载…」打开缩略图窗口，可以只下载其中一个或勾选几个，文件名保留原来的编号。同一作品再次下载会放进原来的文件夹，已有的文件跳过（自动存进「照片」的实况不检查重复，再下载一次就会多一张）。「仅下载音频」下载作品的背景音乐。单个文件失败会自动重试。Windows 版没有苹果「照片」的实况格式，实况图存成同编号的 `.jpg`（照片）+ `.mp4`（动态部分）放在文件夹里，其余做法相同
- 显示描述、封面、分辨率
- 画质二选一（会记住选择）：
  - 「最高画质」（默认）：按 宽×高、再按码率选最大
  - 「优先 H.264（兼容性更好）」：只在 H.264 里按同样规则选；没有 H.264 时退回最高画质。老设备、部分剪辑软件对 H.265 支持不好时用它
- 带进度条下载，默认保存到 `~/Downloads/云海去水印/`
- 可自定义下载位置：主窗口顶部「保存到：」一行可以「更改…」「打开」「恢复默认」；文件夹不存在时下载时自动创建
- 设置窗口（菜单「云海去水印 → 设置…」或 ⌘,）：下载位置、画质、「截断时另存完整描述 .txt」「实况图自动存入「照片」」开关（都默认开），和主界面共用同一份设置
- 「仅下载音频」：提取视频本身的音轨，存为 .m4a（AAC），用系统自带的 AVFoundation；其他来源有单独的 m4a 音频时直接下载它
- 其他来源（非抖音、非 TikTok）：用 yt-dlp 尝试解析，用内置的精简 ffmpeg 把最高分辨率的视频和最佳音频合并成 mp4（不转码）；打开「优先 H.264」时优先 avc1 视频 + m4a 音频。**只是尝试下载，不做去水印**；部分网站（例如需要会员的画质、限制境外访问的网站）可能下载失败
- 下载失败时显示中文原因，例如「下载失败：服务器拒绝了下载请求（403）…」「视频不存在或已被删除」「网络连接失败，请检查网络」；原始英文错误写进系统日志
- 文件名就是完整描述（含 #话题）；同名时自动加 " (2)"、" (3)"；描述为空时用「抖音视频」「TikTok视频」或「视频」（文件名里不含时间日期）
- 描述太长（超过 230 字节）时文件名会被截断，同时在旁边另存一个同名 .txt，里面是完整描述（可在设置里关闭）
- 解析时如果链接和上一次解析的完全一样（可能这次没复制成功），先弹框提醒，可选「继续解析」或「取消」（只在本次运行期间记住上一次的链接）
- 下载成功后弹出「下载成功」提示框（文件名和所在文件夹），并播放一声系统提示音（设置里可关闭）；可「在访达中显示」
- 窗口标题显示当前版本号，例如「云海去水印 v1.5.1」
- 主窗口底部「开源许可证与声明」：在访达中打开 App 里的许可证文件夹（本项目许可证、免责声明、第三方组件声明）

## 原理

- **TikTok**：调用 App 内置的 [yt-dlp](https://github.com/yt-dlp/yt-dlp)，过滤掉带水印的格式后下载。
- **其他网站**：调用内置的 yt-dlp 解析；画面和声音分开的网站，用内置的精简 ffmpeg 合并（只重新封装，不转码）。
- **抖音**：用内嵌的 WebKit 网页打开抖音网页版，截获页面自己请求到的视频详情数据，取其中的无水印播放地址（`play_addr` / `bit_rate`）下载。如果抖音弹出滑块验证，App 会显示一个窗口，在窗口里完成验证后会自动继续。

## 自己编译

### 需要

- macOS 14 或更高版本
- Xcode Command Line Tools（包含 Swift 编译器）。没装过的话，在终端运行：

```bash
xcode-select --install
```

（装了完整的 Xcode 也可以。）

### 编译

在项目文件夹里运行：

```bash
./build.sh
```

会生成 `云海去水印.app`（已做本地 ad-hoc 签名）。

- **yt-dlp 会自动下载**：TikTok 和其他来源依赖 [yt-dlp](https://github.com/yt-dlp/yt-dlp)，版本固定为 2026.11.23。`build.sh` 依次查找 `tools/yt-dlp`、`../tools/yt-dlp`，按 SHA-256 核对版本；都没有或版本不对时，从官方地址 `https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.23/yt-dlp_macos` 下载到 `tools/yt-dlp`，核对后打包进 App。yt-dlp 的许可证为 [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)（公有领域）。
- **ffmpeg 会自动编译**：「其他来源」需要把无声的高画质视频和单独的音频合并成 mp4。`build.sh` 查找 `../tools/ffmpeg-bin/ffmpeg` 和 `ffprobe`，没有时运行 `scripts/build_ffmpeg.sh`，从官方源码编译精简的 LGPL 版（只做重新封装、合并，不转码，只依赖系统库），见下方「第三方组件」。
- **许可证**：`licenses/` 里的所有文件和 `LICENSE` 会复制到 App 的 `Contents/Resources/licenses/`。
- **发布用的 zip**：运行 `./scripts/package_mac.sh`，生成 `dist/yunhai-watermark-remover-mac-arm64.zip`，里面是 `云海去水印.app` 和 `许可证与声明/` 文件夹。
- **图标**：由 `scripts/make_icon.swift` 在编译时生成 `icon-1024.png`，再用 `sips` + `iconutil` 打包成 `AppIcon.icns`。

## 打开

双击 `云海去水印.app`，或：

```bash
open 云海去水印.app
```

第一次打开如果系统提示「无法验证开发者」，请在「系统设置 → 隐私与安全性」里点「仍要打开」，或右键 App 选择「打开」。

## 第三方组件

完整的许可证与第三方组件声明见 [licenses/第三方组件声明.txt](licenses/第三方组件声明.txt)，免责声明见 [licenses/免责声明.txt](licenses/免责声明.txt)。这些文件也随安装包分发：Mac 版在 App 的 `Contents/Resources/licenses/` 和 zip 里的 `许可证与声明/` 文件夹；Windows 版打包在 exe 里，点主窗口底部「开源许可证与声明」会释放出来并打开。

Mac 版 App 的 `Contents/Resources` 里随附以下独立程序，App 只是以子进程方式调用它们（Windows 版打包在 exe 里，首次使用时释放到 `%LOCALAPPDATA%\云海去水印\`，详见 [windows/README.md](windows/README.md#第三方组件)）：

- **yt-dlp** 2026.11.23：许可证为 [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)（公有领域）。来源：https://github.com/yt-dlp/yt-dlp
  - 随附的是 yt-dlp 官方发布的单文件可执行程序（未修改）。这类程序内部打包了 Python 及若干第三方库（例如 Python、OpenSSL、mutagen、certifi 等），它们各有自己的许可证（包括 GPL、LGPL、MPL 等），全文见 yt-dlp 官方提供的 [licenses/yt-dlp-THIRD_PARTY_LICENSES.txt](licenses/yt-dlp-THIRD_PARTY_LICENSES.txt)。这些组件的源码可从各自的原项目获取；按该文件说明，也可以向 yt-dlp 维护者索取。
- **ffmpeg / ffprobe**：版本 9.1，许可证为 LGPL 2.1（GNU Lesser General Public License v2.1，全文见 [licenses/ffmpeg-LGPL-2.1.txt](licenses/ffmpeg-LGPL-2.1.txt)）。
  - 源码：每个 GitHub Release 的附件里都有对应的源码包 `ffmpeg-9.1.tar.xz`；也可以从官方下载 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
  - 作为独立的命令行程序随附，**没有修改 ffmpeg 源码**；未开启 GPL 和 nonfree 组件，静态链接，只依赖系统库。
  - 源码包已用 FFmpeg 官方发布公钥（指纹 `FCF986EA15E6E293A5644F10B4322F04D67658D8`）核对过 GPG 签名，SHA-256 为 `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`。
  - Mac 版用 `scripts/build_ffmpeg.sh` 编译，configure 参数如下（Windows 版见 `windows/scripts/build_ffmpeg_windows.sh`，组件开关相同）：

```text
./configure \
    --prefix=/usr/local \
    --cc=/usr/bin/clang \
    --arch=arm64 --target-os=darwin \
    --extra-cflags=-mmacosx-version-min=14.0 \
    --extra-ldflags=-mmacosx-version-min=14.0 \
    --disable-everything \
    --disable-gpl --disable-nonfree --disable-version3 \
    --disable-autodetect \
    --disable-doc --disable-debug \
    --disable-network \
    --enable-static --disable-shared \
    --disable-ffplay \
    --enable-ffmpeg --enable-ffprobe \
    --enable-protocol=file,pipe \
    --enable-demuxer=mov,matroska,webm_dash_manifest,aac,mp3,ogg,flv,mpegts,hls \
    --enable-muxer=mp4,ipod,mov,matroska,webm,adts,mp3,ogg,opus \
    --enable-parser=h264,hevc,aac,vp9,av1,opus,mpegaudio \
    --enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,vp9_superframe,av1_metadata,extract_extradata \
    --enable-filter=aresample,anull,null,copy \
    --enable-decoder=aac,opus,mp3,h264,hevc,vp9,av1
```

### Windows 版另外包含

- **.NET 运行时**（.NET 10，以 self-contained 方式打包进 exe）：MIT 许可证，见 [licenses/dotnet-runtime-LICENSE.txt](licenses/dotnet-runtime-LICENSE.txt)、[licenses/dotnet-windowsdesktop-LICENSE.txt](licenses/dotnet-windowsdesktop-LICENSE.txt)，第三方声明见 [licenses/dotnet-runtime-THIRD-PARTY-NOTICES.txt](licenses/dotnet-runtime-THIRD-PARTY-NOTICES.txt)。
- **Microsoft WebView2 SDK**（NuGet 包 Microsoft.Web.WebView2）：BSD 风格许可证，见 [licenses/WebView2-SDK-LICENSE.txt](licenses/WebView2-SDK-LICENSE.txt)。WebView2 运行时本身不随本程序分发，使用系统已安装的版本。

本项目自己的代码使用 MIT 许可证。上面这些第三方组件各自遵循自己的许可证，不受本项目 MIT 许可证约束。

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

[MIT](LICENSE)
