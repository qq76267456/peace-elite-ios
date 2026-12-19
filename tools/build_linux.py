#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""build_linux.py - 在 Linux/CI 上用 clang + iPhoneOS SDK 交叉编译 iOS dylib。

与 build_ios.py 的区别：这里把 macOS 专用的 xcrun/xcodebuild 换成交叉参数，
适用于没有 Mac、但手上有一份 iPhoneOS SDK 的环境（例如 GitHub ubuntu runner）。

用法：
  python3 tools/build_linux.py --sdk /path/iPhoneOS16.5.sdk --output build
  python3 tools/build_linux.py --sdk ... --arch arm64        # 单切片
  python3 tools/build_linux.py --sdk ... --dry-run           # 只打印命令

产物：build/PeaceEliteTweak.dylib（fat，arm64 + arm64e）
"""

import argparse
import shutil
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TWEAK = ROOT / "tweak"
FAT_MAGIC = 0xCAFEBABE
FAT_ALIGN = 14
FAT_ALIGN_BYTES = 1 << FAT_ALIGN

FRAMEWORKS = ["Foundation", "UIKit", "CoreGraphics", "CoreMotion", "QuartzCore", "IOKit", "Security"]
INSTALL_NAME = "@executable_path/Frameworks/PeaceEliteTweak.dylib"


def sources():
    return sorted([*TWEAK.glob("*.mm"), *TWEAK.glob("*.m")])


def clang_command(arch, sdk, output, min_ios):
    command = [
        "clang++",
        f"-target", f"{arch}-apple-ios{min_ios}",
        "-isysroot", str(sdk),
        "-fuse-ld=lld",
        "-std=gnu++20",
        "-fobjc-arc",
        "-O2",
        "-fvisibility=hidden",
        "-Wno-deprecated-declarations",
        "-Wno-nullability-completeness",
        "-dynamiclib",
        "-install_name", INSTALL_NAME,
        "-current_version", "1.0.0",
        "-compatibility_version", "1.0.0",
        "-I", str(TWEAK),
        *[str(path) for path in sources()],
    ]
    for framework in FRAMEWORKS:
        command += ["-framework", framework]
    command += ["-o", str(output)]
    return command


def make_fat(slices, output):
    """把多个 thin Mach-O 拼成 fat（big-endian 头，2^14 对齐）。"""
    blobs = [path.read_bytes() for path in slices]
    header_size = 8 + 20 * len(blobs)
    offset = header_size
    entries = []
    for path, blob in zip(slices, blobs):
        offset = (offset + FAT_ALIGN_BYTES - 1) & ~(FAT_ALIGN_BYTES - 1)
        magic = struct.unpack_from("<I", blob, 0)[0]
        is64 = magic == 0xFEEDFACF
        format_int = struct.unpack_from("<i", blob, 4)[0]
        cpusub = struct.unpack_from("<i", blob, 8)[0]
        entries.append((format_int, cpusub, offset, len(blob), blob))
        offset += len(blob)
    payload = bytearray(header_size)
    struct.pack_into(">II", payload, 0, FAT_MAGIC, len(entries))
    cursor = 8
    for cputype, cpusub, slice_offset, size, _ in entries:
        struct.pack_into(">iiIII", payload, cursor, cputype, cpusub, slice_offset, size, FAT_ALIGN)
        cursor += 20
    for cputype, cpusub, slice_offset, size, blob in entries:
        if len(payload) < slice_offset:
            payload.extend(b"\x00" * (slice_offset - len(payload)))
        payload.extend(blob)
        assert len(payload) == slice_offset + size
    output.write_bytes(bytes(payload))
    return output


def thin_arch(path):
    data = path.read_bytes()
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic not in (0xFEEDFACF, 0xFEEDFACE):
        return None
    return struct.unpack_from("<i", data, 4)[0], struct.unpack_from("<i", data, 8)[0]


def main(argv=None):
    parser = argparse.ArgumentParser(description="Linux 侧交叉编译 iOS dylib")
    parser.add_argument("--sdk", required=True, help="iPhoneOS SDK 目录")
    parser.add_argument("--output", default=str(ROOT / "build"))
    parser.add_argument("--arch", action="append", default=None, help="可重复：arm64 / arm64e")
    parser.add_argument("--min-ios", default="15.0")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    sdk = Path(args.sdk)
    if not sdk.is_dir():
        print(f"SDK 目录不存在：{sdk}")
        return 2
    if not (sdk / "System" / "Library" / "Frameworks").is_dir():
        print(f"SDK 结构不对，缺少 System/Library/Frameworks：{sdk}")
        return 2

    arches = args.arch or ["arm64", "arm64e"]
    out_dir = Path(args.output)
    out_dir.mkdir(parents=True, exist_ok=True)
    slices = []

    for arch in arches:
        thin = out_dir / f"PeaceEliteTweak.{arch}"
        command = clang_command(arch, sdk, thin, args.min_ios)
        print("$ " + " ".join(str(part) for part in command))
        if args.dry_run:
            continue
        result = subprocess.run(command)
        if result.returncode != 0:
            print(f"[失败] {arch} 编译退出码 {result.returncode}")
            return 1
        info = thin_arch(thin)
        print(f"[产物] {thin.name} cputype={info[0] if info else '?'} cpusubtype={info[1] if info else '?'} "
              f"字节={thin.stat().st_size}")
        slices.append(thin)

    if args.dry_run:
        return 0

    target = out_dir / "PeaceEliteTweak.dylib"
    if len(slices) == 1:
        shutil.copyfile(slices[0], target)
    else:
        make_fat(slices, target)
    print(f"[fat] {target} 字节={target.stat().st_size}")

    # 用 file/otool 之类的工具做一次人眼校验（CI 上 file 一定有）
    for tool in ("file", "llvm-objdump"):
        located = shutil.which(tool)
        if located:
            subprocess.run([located, "-h", str(target)] if tool == "llvm-objdump" else [located, str(target)])
            break
    return 0


if __name__ == "__main__":
    sys.exit(main())