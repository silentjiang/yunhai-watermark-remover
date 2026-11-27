#!/bin/bash
# 在 macOS / Linux 上编译 Windows 版（需要 .NET 10 SDK）。
# 生成 dist/yunhai-watermark-remover-windows-x64.exe（普通 Windows 电脑）和 dist/yunhai-watermark-remover-windows-arm64.exe（ARM 版 Windows，例如 Mac 上 Parallels 虚拟机里的 Win11）。
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p tools dist
fetch() {
    local name="$1"
    if [ ! -s "tools/$name" ]; then
        echo "==> 下载 $name"
        curl -fL -o "tools/$name" "https://github.com/yt-dlp/yt-dlp/releases/latest/download/$name"
    fi
}
fetch yt-dlp.exe
fetch yt-dlp_arm64.exe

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
