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
- 「仅下载音频」：提取视频本身的音轨，存为 .m4a（AAC），用系统自带的 AVFoundation，不需要 ffmpeg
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
- **图标**：由 `scripts/make_icon.swift` 在编译时生成 `icon-1024.png`，再用 `sips` + `iconutil` 打包成 `AppIcon.icns`。

## 打开

双击 `云海去水印.app`，或：

```bash
open 云海去水印.app
```

第一次打开如果系统提示「无法验证开发者」，请在「系统设置 → 隐私与安全性」里点「仍要打开」，或右键 App 选择「打开」。

## 免责声明

**本软件仅供个人学习使用，禁止任何违规商业用途。请尊重版权及平台条款，不得将去水印后的内容二次传播。严禁任何违反中国法律及使用者所在国家或地区法律的行为。使用本软件产生的一切后果由使用者自行承担，与本软件及开发者无关。**

## 许可证

[MIT](LICENSE)
