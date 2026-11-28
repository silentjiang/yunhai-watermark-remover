# 云海去水印

一个开源、免费的 macOS 小工具：粘贴抖音 / TikTok 的分享文字，解析出视频信息，下载**无水印**的原始视频到本地。

> **Windows 版**（Windows 10 / 11，x64 和 ARM64）见 [windows/](windows/README.md)，使用前请看 [Windows 使用说明](windows/Windows使用说明.md)。

## 功能

- 粘贴分享文字（里面带链接即可），自动提取第一个链接并识别平台
  - 抖音：`v.douyin.com`、`douyin.com`、`iesdouyin.com`
  - TikTok：`tiktok.com`、`vm.tiktok.com`、`vt.tiktok.com`
- 显示描述、封面、分辨率
- 画质二选一（会记住选择）：
  - 「最高画质」（默认）：按 宽×高、再按码率选最大
  - 「优先 H.264（兼容性更好）」：只在 H.264 里按同样规则选；没有 H.264 时退回最高画质。老设备、部分剪辑软件对 H.265 支持不好时用它
- 带进度条下载，默认保存到 `~/Downloads/云海去水印/`
- 可自定义下载位置：主窗口顶部「保存到：」一行可以「更改…」「打开」「恢复默认」；文件夹不存在时下载时自动创建
- 设置窗口（菜单「云海去水印 → 设置…」或 ⌘,）：下载位置、画质、「截断时另存完整描述 .txt」开关（默认开），和主界面共用同一份设置
- 「仅下载音频」：提取视频本身的音轨，存为 .m4a（AAC），用系统自带的 AVFoundation；其他来源有单独的 m4a 音频时直接下载它
- 其他来源（非抖音、非 TikTok）：用 yt-dlp 尝试解析，用内置的精简 ffmpeg 把最高分辨率的视频和最佳音频合并成 mp4（不转码）；打开「优先 H.264」时优先 avc1 视频 + m4a 音频
- 文件名就是完整描述（含 #话题）；同名时自动加 " (2)"、" (3)"；描述为空时用「抖音视频」或「TikTok视频」（文件名里不含时间日期）
- 描述太长（超过 230 字节）时文件名会被截断，同时在旁边另存一个同名 .txt，里面是完整描述（可在设置里关闭）
- 下载完成后可「在访达中显示」
- 暂不支持图文作品

## 原理

- **TikTok**：调用 App 内置的 [yt-dlp](https://github.com/yt-dlp/yt-dlp)，过滤掉带水印的格式后下载。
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

- **yt-dlp 会自动下载**：TikTok 下载依赖 [yt-dlp](https://github.com/yt-dlp/yt-dlp)。`build.sh` 依次查找 `tools/yt-dlp`、`../tools/yt-dlp`，都没有时自动从官方地址 `https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos` 下载到 `tools/yt-dlp`，然后打包进 App。yt-dlp 的许可证为 [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)（公有领域）。
- **ffmpeg 会自动编译**：「其他来源」需要把无声的高画质视频和单独的音频合并成 mp4。`build.sh` 查找 `../tools/ffmpeg-bin/ffmpeg` 和 `ffprobe`，没有时运行 `scripts/build_ffmpeg.sh`，从官方源码编译精简的 LGPL 版（只做重新封装、合并，不转码，只依赖系统库），见下方「第三方组件」。
- **图标**：由 `scripts/make_icon.swift` 在编译时生成 `icon-1024.png`，再用 `sips` + `iconutil` 打包成 `AppIcon.icns`。

## 打开

双击 `云海去水印.app`，或：

```bash
open 云海去水印.app
```

第一次打开如果系统提示「无法验证开发者」，请在「系统设置 → 隐私与安全性」里点「仍要打开」，或右键 App 选择「打开」。

## 第三方组件

Mac 版 App 的 `Contents/Resources` 里随附以下独立程序，App 只是以子进程方式调用它们：

- **yt-dlp**：许可证为 [Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)（公有领域）。来源：https://github.com/yt-dlp/yt-dlp
- **ffmpeg / ffprobe**：版本 9.1，许可证为 LGPL 2.1（GNU Lesser General Public License v2.1，全文见 [licenses/ffmpeg-LGPL-2.1.txt](licenses/ffmpeg-LGPL-2.1.txt)，App 内为 `Contents/Resources/COPYING.LGPLv2.1`）。
  - 源码：https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
  - 作为独立的命令行程序随附，**没有修改 ffmpeg 源码**；未开启 GPL 和 nonfree 组件，静态链接，只依赖 macOS 系统库。
  - 用 `scripts/build_ffmpeg.sh` 编译，configure 参数如下：

```text
./configure \
    --prefix="$SRC_DIR/install" \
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

## 免责声明 / Disclaimer

**免责声明**

本软件为开源工具，仅供个人学习与研究使用，不得用于任何商业用途。

使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。

本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。

**Disclaimer**

This is open-source software intended solely for personal learning and research. Commercial use is not permitted.

Users must comply with the laws and regulations of their own country or region, as well as the terms of service of the platform the content comes from. All downloaded content remains the property of its original creators. Do not redistribute or otherwise use it without the rights holder's permission.

This software is provided "as is", without warranty of any kind, express or implied. To the maximum extent permitted by applicable law, the developer is not liable for any direct or indirect consequences arising from its use. By using this software, you acknowledge that you have read and agree to this disclaimer.

## 许可证

[MIT](LICENSE)
