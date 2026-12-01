#!/bin/bash
# 在 Linux（或 macOS）上用 mingw-w64 交叉编译 Windows x64 版精简 LGPL ffmpeg / ffprobe，
# 配置与 Mac 版 scripts/build_ffmpeg.sh 相同（只做重新封装、合并，不做转码）。
# Windows ARM 版也随附这个 x64 版：Windows 11 ARM 可以通过系统自带的 x64 模拟运行它。
# 需要：x86_64-w64-mingw32-gcc（Ubuntu: apt install mingw-w64）。
# 源码：windows/tools/ffmpeg-src/ffmpeg-9.1.tar.xz（需事先放好，或可联网自动下载）；
# 产物：windows/tools/ffmpeg-win-x64/{ffmpeg.exe,ffprobe.exe}，已存在就跳过。
set -euo pipefail
cd "$(dirname "$0")/.."

FFMPEG_VERSION="9.1"
# 与 Mac 版脚本一致；这份 tarball 已用 FFmpeg 官方发布公钥
# FCF986EA15E6E293A5644F10B4322F04D67658D8 核对过 GPG 签名。
FFMPEG_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"

SRC_DIR="$PWD/tools/ffmpeg-src"
BIN_DIR="$PWD/tools/ffmpeg-win-x64"
TARBALL="ffmpeg-$FFMPEG_VERSION.tar.xz"

if [ -s "$BIN_DIR/ffmpeg.exe" ] && [ -s "$BIN_DIR/ffprobe.exe" ]; then
    echo "==> Windows 版 ffmpeg 已存在：$BIN_DIR（跳过编译）"
    exit 0
fi

mkdir -p "$SRC_DIR" "$BIN_DIR"
cd "$SRC_DIR"
if [ ! -f "$TARBALL" ]; then
    echo "==> 下载 https://ffmpeg.org/releases/$TARBALL"
    curl -fL -o "$TARBALL.tmp" "https://ffmpeg.org/releases/$TARBALL"
    mv "$TARBALL.tmp" "$TARBALL"
fi
echo "==> 校验 sha256"
if command -v sha256sum >/dev/null; then actual="$(sha256sum "$TARBALL" | awk '{print $1}')"
else actual="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"; fi
if [ "$actual" != "$FFMPEG_SHA256" ]; then
    echo "错误：$TARBALL 的 sha256 不匹配（期望 $FFMPEG_SHA256，实际 $actual）" >&2
    exit 1
fi

BUILD="$SRC_DIR/build-win-x64"
rm -rf "$BUILD"; mkdir -p "$BUILD"
tar -xf "$TARBALL" -C "$BUILD"
cd "$BUILD/ffmpeg-$FFMPEG_VERSION"

echo "==> configure"
# --prefix 用中性的 /usr/local：它会被写进 ffmpeg -version 显示的配置里，不用本机路径（本脚本不运行 make install）。
./configure \
    --prefix=/usr/local \
    --enable-cross-compile --cross-prefix=x86_64-w64-mingw32- \
    --arch=x86_64 --target-os=mingw32 \
    --extra-ldflags="-static -static-libgcc" \
    --disable-everything \
    --disable-gpl --disable-nonfree --disable-version3 \
    --disable-autodetect --enable-w32threads \
    --disable-doc --disable-debug \
    --disable-network \
    --disable-x86asm \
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

echo "==> make"
make -j"$(nproc 2>/dev/null || sysctl -n hw.ncpu)"

cp ffmpeg.exe ffprobe.exe "$BIN_DIR/"
x86_64-w64-mingw32-strip "$BIN_DIR/ffmpeg.exe" "$BIN_DIR/ffprobe.exe"
cp COPYING.LGPLv2.1 "$BIN_DIR/"

echo "==> 检查依赖（只应有 Windows 系统 DLL）"
for b in ffmpeg.exe ffprobe.exe; do
    x86_64-w64-mingw32-objdump -p "$BIN_DIR/$b" | grep "DLL Name" | sed 's/^/    /'
done
if x86_64-w64-mingw32-objdump -p "$BIN_DIR/ffmpeg.exe" | grep "DLL Name" | grep -qiE 'libgcc|libwinpthread|libstdc'; then
    echo "错误：依赖了 mingw 运行库 DLL" >&2; exit 1
fi
echo "==> 检查没有写进本机路径"
for b in ffmpeg.exe ffprobe.exe; do
    if LC_ALL=C grep -qa -e "$HOME" -e "$SRC_DIR" "$BIN_DIR/$b"; then
        echo "错误：$b 里含有本机路径" >&2; exit 1
    fi
done
echo "==> 完成：$BIN_DIR"
ls -la "$BIN_DIR"
