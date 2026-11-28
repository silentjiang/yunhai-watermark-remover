#!/usr/bin/env python3
"""用 Mac 版的 icon-1024.png 生成 Windows 图标 windows/YunHai/Assets/AppIcon.ico。

先运行 ./build.sh（会生成 icon-1024.png），再运行：
    python3 scripts/make_windows_ico.py
用系统自带的 sips 缩放出 16/24/32/48/64/128/256 七个尺寸，按 ICO 格式直接内嵌 PNG 数据，不需要第三方库。
"""
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "icon-1024.png")
OUT = os.path.join(ROOT, "windows", "YunHai", "Assets", "AppIcon.ico")
SIZES = [16, 24, 32, 48, 64, 128, 256]


def main() -> int:
    if not os.path.isfile(SRC):
        print(f"错误：找不到 {SRC}，请先运行 ./build.sh 生成图标", file=sys.stderr)
        return 1
    images = []
    with tempfile.TemporaryDirectory() as tmp:
        for s in SIZES:
            png = os.path.join(tmp, f"icon_{s}.png")
            subprocess.run(["sips", "-z", str(s), str(s), SRC, "--out", png],
                           check=True, stdout=subprocess.DEVNULL)
            with open(png, "rb") as f:
                data = f.read()
            if not data.startswith(b"\x89PNG"):
                print(f"错误：{s}px 不是 PNG", file=sys.stderr)
                return 1
            images.append((s, data))

    # ICONDIR + 每个尺寸一个 ICONDIRENTRY，后面依次放 PNG 数据
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries, blobs = b"", b""
    for s, data in images:
        dim = 0 if s >= 256 else s          # 256 在 ICO 里写成 0
        entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset)
        blobs += data
        offset += len(data)
    with open(OUT, "wb") as f:
        f.write(header + entries + blobs)
    print(f"已生成 {OUT}（{len(images)} 个尺寸：{', '.join(map(str, SIZES))}）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
