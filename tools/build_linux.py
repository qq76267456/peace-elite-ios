#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""build_linux.py - 在 Linux/CI 上用 clang + iPhoneOS SDK 交叉编译 iOS dylib。

要点：
  * .mm 走 clang++（gnu++20），.m 走 clang（gnu11）—— 混在一起会被 clang 拒绝；
  * 每个 arch 单独编 .o 再链接，最后拼 fat（arm64 + arm64e）；
  * 产物未签名，注入时由 TrollFools / TrollStore 统一重签。

用法：
  python3 tools/build_linux.py --sdk /path/iPhoneOS16.5.sdk --output build
  python3 tools/build_linux.py --sdk ... --arch arm64 --dry-run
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


def common_flags(arch, sdk, min_ios):
    return [
        f"-target", f"{arch}-apple-ios{min_ios}",
        "-isysroot", str(sdk),
        "-fobjc-arc",
        "-O2",
        "-fvisibility=hidden",
        "-Wno-deprecated-declarations",
        "-Wno-nullability-completeness",
        "-Wno-unused-command-line-argument",
        "-I", str(TWEAK),
    ]


def compile_command(source, arch, sdk, min_ios, obj):
    if source.suffix == ".mm":
        compiler = ["clang++", "-std=gnu++20"]
    else:
        compiler = ["clang", "-std=gnu11"]
    return [*compiler, *common_flags(arch, sdk, min_ios), "-c", str(source), "-o", str(obj)]


def link_command(arch, sdk, min_ios, objects, output):
    command = ["clang++", *common_flags(arch, sdk, min_ios), "-fuse-ld=lld",
               "-dynamiclib", "-install_name", INSTALL_NAME,
               "-current_version", "1.0.0", "-compatibility_version", "1.0.0",
               *[str(path) for path in objects]]
    for framework in FRAMEWORKS:
        command += ["-framework", framework]
    command += ["-o", str(output)]
    return command


def make_fat(slices, output):
    blobs = [path.read_bytes() for path in slices]
    header_size = 8 + 20 * len(blobs)
    offset = header_size
    entries = []
    for blob in blobs:
        offset = (offset + FAT_ALIGN_BYTES - 1) & ~(FAT_ALIGN_BYTES - 1)
        magic = struct.unpack_from("<I", blob, 0)[0]
        if magic not in (0xFEEDFACF, 0xFEEDFACE):
            raise SystemExit("切片不是 Mach-O")
        cputype = struct.unpack_from("<i", blob, 4)[0]
        cpusub = struct.unpack_from("<i", blob, 8)[0]
        entries.append((cputype, cpusub, offset, len(blob), blob))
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
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)

    sdk = Path(args.sdk)
    if not sdk.is_dir():
        print(f"SDK 目录不存在：{sdk}")
        return 2
    if not (sdk / "System" / "Library" / "Frameworks").is_dir():
        print(f"SDK 结构不对，缺少 System/Library/Frameworks：{sdk}")
        return 2

    out_dir = Path(args.output)
    out_dir.mkdir(parents=True, exist_ok=True)
    # 默认只出 arm64：ld64.lld 尚不支持 arm64e 的 authenticated-pointer 重定位，
    # arm64e 设备（A12 以上）同样可以加载 arm64 切片，注入后再由 TrollStore 重签。
    arches = args.arch or ["arm64"]
    sources_list = sources()
    print(f"[源文件] {len(sources_list)} 个：{[s.name for s in sources_list]}")
    slices = []

    for arch in arches:
        obj_dir = out_dir / "obj" / arch
        obj_dir.mkdir(parents=True, exist_ok=True)
        objects = []
        failures = []
        for source in sources_list:
            obj = obj_dir / (source.stem + ".o")
            command = compile_command(source, arch, sdk, args.min_ios, obj)
            print("$ " + " ".join(command))
            if args.dry_run:
                objects.append(obj)
                continue
            result = subprocess.run(command)
            if result.returncode != 0:
                print(f"[失败] {arch} 编译 {source.name} 退出码 {result.returncode}")
                failures.append(source.name)
            objects.append(obj)

        if failures:
            print(f"[汇总] {arch} 有 {len(failures)} 个文件编译失败：{failures}（一次列全，便于一起修）")
            return 1

        thin = out_dir / f"PeaceEliteTweak.{arch}"
        link = link_command(arch, sdk, args.min_ios, objects, thin)
        print("$ " + " ".join(link))
        if args.dry_run:
            continue
        result = subprocess.run(link)
        if result.returncode != 0:
            print(f"[失败] {arch} 链接退出码 {result.returncode}")
            return 1
        info = thin_arch(thin)
        print(f"[产物] {thin.name} cputype={info[0]} cpusubtype={info[1]} 字节={thin.stat().st_size}")
        slices.append(thin)

    if args.dry_run:
        return 0

    target = out_dir / "PeaceEliteTweak.dylib"
    if len(slices) == 1:
        shutil.copyfile(slices[0], target)
    else:
        make_fat(slices, target)
    print(f"[fat] {target} 字节={target.stat().st_size}")

    for tool in ("file", "llvm-objdump"):
        located = shutil.which(tool)
        if located:
            subprocess.run([located, "-h", str(target)] if tool == "llvm-objdump" else [located, str(target)])
            break
    return 0


if __name__ == "__main__":
    sys.exit(main())
