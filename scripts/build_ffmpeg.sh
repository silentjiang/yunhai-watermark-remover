#!/bin/bash
# 从官方源码编译精简的 LGPL 版 ffmpeg / ffprobe（只做重新封装、合并，不做转码），供 Mac 版内置使用。
# 源码放 ../tools/ffmpeg-src/，产物放 ../tools/ffmpeg-bin/{ffmpeg,ffprobe}；产物已存在就跳过。
# 不开启 GPL / nonfree，不依赖 Homebrew 等第三方库，只链接系统库。
set -euo pipefail
cd "$(dirname "$0")/.."

FFMPEG_VERSION="9.1"
# ffmpeg.org 只提供 GPG 签名（.asc），不提供 sha256 文件。
# 这里固定首次下载时算出的 sha256；有 gpg 时再额外校验签名。
FFMPEG_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
# FFmpeg 发布签名公钥（ffmpeg-devel）指纹
FFMPEG_GPG_FPR="FCF986EA15E6E293A5644F10B4322F04D67658D8"

TOOLS="$(cd .. && pwd)/tools"
SRC_DIR="$TOOLS/ffmpeg-src"
BIN_DIR="$TOOLS/ffmpeg-bin"
TARBALL="ffmpeg-$FFMPEG_VERSION.tar.xz"
URL="https://ffmpeg.org/releases/$TARBALL"

if [ -x "$BIN_DIR/ffmpeg" ] && [ -x "$BIN_DIR/ffprobe" ]; then
    echo "==> ffmpeg 已存在：$BIN_DIR（跳过编译）"
    exit 0
fi

mkdir -p "$SRC_DIR" "$BIN_DIR"
cd "$SRC_DIR"

if [ ! -f "$TARBALL" ]; then
    echo "==> 下载 $URL"
    curl -fL -o "$TARBALL.tmp" "$URL"
    mv "$TARBALL.tmp" "$TARBALL"
fi
curl -fsSL -o "$TARBALL.asc" "$URL.asc" || true

echo "==> 校验 sha256"
actual="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
if [ "$actual" != "$FFMPEG_SHA256" ]; then
    echo "错误：$TARBALL 的 sha256 不匹配" >&2
    echo "  期望 $FFMPEG_SHA256" >&2
    echo "  实际 $actual" >&2
    exit 1
fi
if command -v gpg >/dev/null && [ -s "$TARBALL.asc" ]; then
    echo "==> 校验 GPG 签名"
    gpg --batch --recv-keys "$FFMPEG_GPG_FPR" >/dev/null 2>&1 || true
    gpg --batch --verify "$TARBALL.asc" "$TARBALL"
else
    echo "==> 没有 gpg，跳过签名校验（已校验 sha256）"
fi

SRC="$SRC_DIR/ffmpeg-$FFMPEG_VERSION"
if [ ! -f "$SRC/configure" ]; then
    echo "==> 解压"
    tar -xf "$TARBALL"
fi

cd "$SRC"
echo "==> configure"
# --prefix 用中性的 /usr/local：它会被写进 ffmpeg -version 显示的配置里，
# 不用本机路径，避免暴露用户名和文件夹结构（本脚本不运行 make install）。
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

echo "==> make"
make -j"$(sysctl -n hw.ncpu)"

cp ffmpeg ffprobe "$BIN_DIR/"
strip "$BIN_DIR/ffmpeg" "$BIN_DIR/ffprobe"

echo "==> 检查依赖（只应有系统库）"
for b in ffmpeg ffprobe; do
    deps="$(otool -L "$BIN_DIR/$b" | tail -n +2 | awk '{print $1}')"
    echo "$b:"; echo "$deps" | sed 's/^/    /'
    if echo "$deps" | grep -vqE '^(/usr/lib/|/System/Library/)'; then
        echo "错误：$b 依赖了非系统库" >&2
        exit 1
    fi
done

echo "==> 检查没有写进本机路径"
for b in ffmpeg ffprobe; do
    if LC_ALL=C grep -qa -e "$HOME" -e "$SRC_DIR" "$BIN_DIR/$b"; then
        echo "错误：$b 里含有本机路径" >&2
        exit 1
    fi
done

echo "==> 完成：$BIN_DIR"
ls -la "$BIN_DIR"
