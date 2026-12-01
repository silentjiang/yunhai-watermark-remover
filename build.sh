#!/bin/bash
# 编译并组装 云海去水印.app
set -euo pipefail
cd "$(dirname "$0")"

APP="云海去水印.app"

echo "==> swift build -c release"
swift build -c release

BIN="$(swift build -c release --show-bin-path)/YunHai"

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 空的中文本地化目录：让系统菜单（设置…、退出等）显示中文
mkdir -p "$APP/Contents/Resources/zh-Hans.lproj"
cp "$BIN" "$APP/Contents/MacOS/YunHai"

echo "==> 生成图标"
ICON_PNG="icon-1024.png"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
rm -f "$ICON_PNG"
if ! swift scripts/make_icon.swift "$ICON_PNG"; then
    echo "错误：图标生成脚本 scripts/make_icon.swift 运行失败" >&2
    exit 1
fi
if [ ! -s "$ICON_PNG" ]; then
    echo "错误：没有生成 $ICON_PNG" >&2
    exit 1
fi
for s in 16 32 128 256 512; do
    sips -z $s $s "$ICON_PNG" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$ICON_PNG" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
if ! iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    echo "错误：iconutil 打包 AppIcon.icns 失败" >&2
    exit 1
fi
rm -rf "$(dirname "$ICONSET")"
if [ ! -s "$APP/Contents/Resources/AppIcon.icns" ]; then
    echo "错误：AppIcon.icns 不存在或为空" >&2
    exit 1
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hans</string></array>
    <key>CFBundleExecutable</key><string>YunHai</string>
    <key>CFBundleIdentifier</key><string>io.github.yunhai.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>云海去水印</string>
    <key>CFBundleDisplayName</key><string>云海去水印</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2.0</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key><true/>
    </dict>
</dict>
</plist>
PLIST

# yt-dlp：优先 tools/yt-dlp（本项目内），其次 ../tools/yt-dlp；都没有就从官方地址下载
YTDLP_URL="https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"
if [ -f "tools/yt-dlp" ]; then
    YTDLP="tools/yt-dlp"
elif [ -f "../tools/yt-dlp" ]; then
    YTDLP="../tools/yt-dlp"
else
    echo "==> 没找到 yt-dlp（TikTok 下载需要它），正在从官方地址下载："
    echo "    $YTDLP_URL"
    echo "    （yt-dlp 是开源软件，许可证为 Unlicense）"
    mkdir -p tools
    if ! curl -fL --retry 3 -o "tools/yt-dlp.download" "$YTDLP_URL"; then
        rm -f "tools/yt-dlp.download"
        echo "错误：下载 yt-dlp 失败。请检查网络，或手动下载 $YTDLP_URL" >&2
        echo "      保存为 $(pwd)/tools/yt-dlp 后重新运行 ./build.sh" >&2
        exit 1
    fi
    mv "tools/yt-dlp.download" "tools/yt-dlp"
    chmod +x "tools/yt-dlp"
    YTDLP="tools/yt-dlp"
fi
echo "==> 使用 yt-dlp：$YTDLP"
cp "$YTDLP" "$APP/Contents/Resources/yt-dlp"
chmod +x "$APP/Contents/Resources/yt-dlp"
xattr -c "$APP/Contents/Resources/yt-dlp" 2>/dev/null || true

# ffmpeg / ffprobe：精简 LGPL 版，只用于「其他来源」合并音视频（不转码）。
# 没有 ../tools/ffmpeg-bin 就调用 scripts/build_ffmpeg.sh 从官方源码编译。
FFMPEG_BIN="../tools/ffmpeg-bin"
if [ ! -x "$FFMPEG_BIN/ffmpeg" ] || [ ! -x "$FFMPEG_BIN/ffprobe" ]; then
    echo "==> 没找到 $FFMPEG_BIN，编译精简 ffmpeg"
    ./scripts/build_ffmpeg.sh
fi
FFMPEG_LICENSE="../tools/ffmpeg-src/ffmpeg-9.1/COPYING.LGPLv2.1"
[ -f "$FFMPEG_LICENSE" ] || FFMPEG_LICENSE="licenses/ffmpeg-LGPL-2.1.txt"
echo "==> 使用 ffmpeg：$FFMPEG_BIN"
for b in ffmpeg ffprobe; do
    cp "$FFMPEG_BIN/$b" "$APP/Contents/Resources/$b"
    chmod +x "$APP/Contents/Resources/$b"
    xattr -c "$APP/Contents/Resources/$b" 2>/dev/null || true
done
cp "$FFMPEG_LICENSE" "$APP/Contents/Resources/COPYING.LGPLv2.1"

# 确认 Info.plist 里的图标设置
if [ "$(plutil -extract CFBundleIconFile raw "$APP/Contents/Info.plist" 2>/dev/null)" != "AppIcon" ]; then
    echo "错误：Info.plist 里 CFBundleIconFile 不是 AppIcon" >&2
    exit 1
fi

echo "==> codesign"
# 内置的命令行工具分别 ad hoc 签名，再签整个 App
for b in yt-dlp ffmpeg ffprobe; do
    codesign --force -s - "$APP/Contents/Resources/$b"
done
codesign --force -s - "$APP"
codesign --verify --strict "$APP"

# 每次都是重新生成的 .app，让访达/程序坞刷新图标缓存
touch "$APP"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$(pwd)/$APP" || true

echo "==> 完成：$(pwd)/$APP ($(du -sh "$APP" | cut -f1))"
