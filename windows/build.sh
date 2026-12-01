#!/bin/bash
# 在 macOS / Linux 上编译 Windows 版（需要 .NET 10 SDK）。
# 另外需要 x86_64-w64-mingw32-gcc（Ubuntu: apt install mingw-w64），用来编译内置的精简 ffmpeg。
# 生成 dist/yunhai-watermark-remover-windows-x64.exe（普通 Windows 电脑）和 dist/yunhai-watermark-remover-windows-arm64.exe（ARM 版 Windows，例如 Mac 上 Parallels 虚拟机里的 Win11）。
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p tools dist
# yt-dlp：固定版本（与 licenses/第三方组件声明.txt 一致），按 SHA-256 核对，不对就重新下载
YTDLP_VERSION="2026.11.23"
sha_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }
fetch() {
    local name="$1" sha="$2"
    if [ -s "tools/$name" ] && [ "$(sha_of "tools/$name")" = "$sha" ]; then return; fi
    echo "==> 下载 yt-dlp $YTDLP_VERSION：$name"
    curl -fL -o "tools/$name.download" "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/$name"
    if [ "$(sha_of "tools/$name.download")" != "$sha" ]; then
        rm -f "tools/$name.download"; echo "错误：$name 的 SHA-256 不对" >&2; exit 1
    fi
    mv "tools/$name.download" "tools/$name"
}
fetch yt-dlp.exe 622ed48023cac1daa52a3bf3a6ac38f03514de214b5f0fa069389fd0f6d17e5c
fetch yt-dlp_arm64.exe 9bb324203d02970b70dab6c9f6a48bd5ff185db7859d562cdacd1dc655ccb72a

# 精简 LGPL ffmpeg（x64，两个版本都用它），需要 mingw-w64；已编译过就跳过
./scripts/build_ffmpeg_windows.sh

for arch in x64 arm64; do
    echo "==> 编译 win-$arch"
    rm -rf "build/$arch"
    dotnet publish YunHai/YunHai.csproj -c Release -r "win-$arch" --self-contained true \
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
        -p:EnableCompressionInSingleFile=true -p:DebugType=none \
        -o "build/$arch"
    cp "build/$arch/云海去水印.exe" "dist/yunhai-watermark-remover-windows-$arch.exe"
done
ls -lh dist
