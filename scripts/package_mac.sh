#!/bin/bash
# 把 build.sh 生成的 云海去水印.app 打成发布用的 zip：
#   云海去水印.app
#   许可证与声明/（本项目许可证、免责声明、第三方组件声明和各组件许可证全文）
# 用法：./scripts/package_mac.sh [输出目录]（默认 dist/）
set -euo pipefail
cd "$(dirname "$0")/.."

APP="云海去水印.app"
OUT_DIR="${1:-dist}"
ZIP_NAME="yunhai-watermark-remover-mac-arm64.zip"

[ -d "$APP" ] || { echo "错误：没有 $APP，请先运行 ./build.sh" >&2; exit 1; }
[ -d "$APP/Contents/Resources/licenses" ] || { echo "错误：$APP 里没有 licenses 文件夹" >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$APP"
mkdir -p "$STAGE/许可证与声明"
cp "$APP/Contents/Resources/licenses/"* "$STAGE/许可证与声明/"

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR/$ZIP_NAME"
# 不加 --keepParent：zip 里直接是 云海去水印.app 和 许可证与声明/；--norsrc：不带扩展属性，在 Windows/Linux 上解压不会多出 __MACOSX 文件夹
ditto -c -k --norsrc "$STAGE" "$OUT_DIR/$ZIP_NAME"
echo "==> 完成：$OUT_DIR/$ZIP_NAME"
shasum -a 256 "$OUT_DIR/$ZIP_NAME"
