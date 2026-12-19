#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""insert_dylib.py - 纯 Python 版 Mach-O 注入器（arm64 / fat 通用）。

用途：给和平精英主二进制追加一条 LC_LOAD_DYLIB，让 TrollStore 启动时加载
PeaceEliteTweak.dylib。逻辑与 optool / insert_dylib 一致：
  1. 解析 mach_header_64 + load commands；
  2. 在 __TEXT 段的头部空隙（首个 section 的文件偏移之前）里追加 load command；
  3. 修正 ncmds / sizeofcmds；
  4. 默认剥离 LC_CODE_SIGNATURE（改过的二进制原签名必然失效，签名交给 ldid）。

用法：
  python insert_dylib.py --strip-signature \
      "@executable_path/Frameworks/PeaceEliteTweak.dylib" ShadowTrackerExtra \
      --output ShadowTrackerExtra.patched
"""

import argparse
import struct
import sys
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0C
LC_CODE_SIGNATURE = 0x1D
CPU_TYPE_ARM64 = 0x0100000C

HEADER_FMT = "<IiiIIII I"          # 32 字节
HEADER_SIZE = 32
SEGMENT64_FMT = "<II16sQQQQ iiII"
SEGMENT64_SIZE = 72
SECTION64_SIZE = 80
DYLIB_CMD_SIZE = 24


def align(value: int, boundary: int) -> int:
    return (value + boundary - 1) & ~(boundary - 1)


def parse_header(data: bytes, offset: int):
    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from(
        HEADER_FMT, data, offset)
    return dict(magic=magic, cputype=cputype, cpusubtype=cpusubtype, filetype=filetype,
                ncmds=ncmds, sizeofcmds=sizeofcmds, flags=flags, reserved=reserved)


def iter_commands(data: bytes, base: int, header: dict):
    cursor = base + HEADER_SIZE
    for _ in range(header["ncmds"]):
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        yield cursor, cmd, cmdsize, data[cursor:cursor + cmdsize]
        cursor += cmdsize


def find_text_padding(data: bytes, base: int, header: dict) -> int:
    """返回 load command 区可用的空闲字节数（__TEXT 段头到首个 section 之间）。"""
    first_section_offset = None
    header_end = None
    for cursor, cmd, cmdsize, payload in iter_commands(data, base, header):
        if cmd == LC_SEGMENT_64:
            (_, _, segname, vmaddr, vmsize, fileoff, filesize, maxprot, initprot,
             nsects, flags) = struct.unpack_from(SEGMENT64_FMT, payload, 0)
            name = segname.rstrip(b"\x00")
            if name == b"__TEXT":
                section_cursor = SEGMENT64_SIZE
                for _ in range(nsects):
                    sect = payload[section_cursor:section_cursor + SECTION64_SIZE]
                    # SECTION_64: sectname[16] segname[16] addr(8) size(8) offset(4)@0x30
                    sect_offset = struct.unpack_from("<I", sect, 0x30)[0]
                    if sect_offset:
                        first_section_offset = sect_offset if first_section_offset is None \
                            else min(first_section_offset, sect_offset)
                    section_cursor += SECTION64_SIZE
                header_end = fileoff  # __TEXT 段文件偏移，通常为 0
    if first_section_offset is None:
        return 0
    load_end = HEADER_SIZE + header["sizeofcmds"]
    return max(0, first_section_offset - load_end)


def build_dylib_command(install_name: str, timestamp: int = 2,
                        current_version: int = 0x10000,
                        compatibility_version: int = 0x10000) -> bytes:
    name_bytes = install_name.encode("utf-8") + b"\x00"
    cmdsize = align(DYLIB_CMD_SIZE + len(name_bytes), 8)
    payload = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, DYLIB_CMD_SIZE,
                          timestamp, current_version, compatibility_version)
    payload += name_bytes
    payload += b"\x00" * (cmdsize - len(payload))
    return payload


def inject_thin(data: bytes, install_name: str, strip_signature: bool) -> bytes:
    header = parse_header(data, 0)
    if header["magic"] != MH_MAGIC_64:
        raise SystemExit("不是小端 64 位 Mach-O，检查文件是否为 arm64 主二进制")
    if header["magic"] == MH_CIGAM_64:
        raise SystemExit("大端 Mach-O，本工具只处理小端")

    padding = find_text_padding(data, 0, header)
    command = build_dylib_command(install_name)
    if padding < len(command):
        raise SystemExit(f"头部空隙仅 {padding} 字节，放不下 {len(command)} 字节的 LC_LOAD_DYLIB；"
                         "先用 ldid/optool 扩充头部或用 --force-pad 处理")

    out = bytearray(data)
    insert_at = HEADER_SIZE + header["sizeofcmds"]
    out[insert_at:insert_at + len(command)] = command

    ncmds = header["ncmds"] + 1
    sizeofcmds = header["sizeofcmds"] + len(command)
    struct.pack_into("<II", out, 16, ncmds, sizeofcmds)

    if strip_signature:
        # 重新遍历一次，把 LC_CODE_SIGNATURE 改成无效的 LC_NOTE 占位（保持 cmdsize 不变）。
        patched = parse_header(bytes(out), 0)
        for cursor, cmd, cmdsize, payload in iter_commands(bytes(out), 0, patched):
            if cmd == LC_CODE_SIGNATURE:
                struct.pack_into("<I", out, cursor, 0x31)  # LC_NOTE：系统忽略
                break
    return bytes(out)


def parse_fat(data: bytes):
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic not in (FAT_MAGIC, FAT_MAGIC_64):
        return None
    count = struct.unpack_from(">I", data, 4)[0]
    if magic == FAT_MAGIC:
        entry_fmt, entry_size = ">IIIII", 20
    else:
        entry_fmt, entry_size = ">IIQQII", 32
    slices = []
    for index in range(count):
        cputype, cpusubtype, offset, size, align_exp = struct.unpack_from(
            entry_fmt, data, 8 + index * entry_size)[:5]
        slices.append(dict(cputype=cputype, cpusubtype=cpusubtype, offset=offset, size=size,
                           align=align_exp))
    return magic, slices


def inject_fat(data: bytes, install_name: str, strip_signature: bool) -> bytes:
    magic, slices = parse_fat(data)
    blobs = []
    changed = False
    for entry in slices:
        body = data[entry["offset"]:entry["offset"] + entry["size"]]
        if entry["cputype"] == CPU_TYPE_ARM64:
            body = inject_thin(body, install_name, strip_signature)
            changed = True
        blobs.append((entry, body))
    if not changed:
        raise SystemExit("fat 二进制里没有 arm64 切片")

    header_size = 8 + 20 * len(blobs) if magic == FAT_MAGIC else 8 + 32 * len(blobs)
    header_size = align(header_size, 0x4000)
    out = bytearray(header_size)
    struct.pack_into(">II", out, 0, magic, len(blobs))
    cursor = header_size
    for index, (entry, body) in enumerate(blobs):
        boundary = 1 << entry["align"]
        cursor = align(cursor, boundary)
        if cursor > len(out):
            out.extend(b"\x00" * (cursor - len(out)))
        out[cursor:cursor + len(body)] = body
        if magic == FAT_MAGIC:
            struct.pack_into(">IIIII", out, 8 + index * 20, entry["cputype"], entry["cpusubtype"],
                             cursor, len(body), entry["align"])
        else:
            struct.pack_into(">IIQQII", out, 8 + index * 32, entry["cputype"], entry["cpusubtype"],
                             cursor, len(body), entry["align"], 0)
        cursor += len(body)
    return bytes(out)


def main(argv=None):
    parser = argparse.ArgumentParser(description="给 Mach-O 二进制追加 LC_LOAD_DYLIB")
    parser.add_argument("install_name", help="如 @executable_path/Frameworks/PeaceEliteTweak.dylib")
    parser.add_argument("binary", help="待注入的主二进制")
    parser.add_argument("--output", "-o", help="输出路径，默认原地写入")
    parser.add_argument("--strip-signature", action="store_true",
                        help="把 LC_CODE_SIGNATURE 改成无效占位，签名交给 ldid 重做")
    args = parser.parse_args(argv)

    source = Path(args.binary)
    data = source.read_bytes()
    if parse_fat(data):
        result = inject_fat(data, args.install_name, args.strip_signature)
    else:
        result = inject_thin(data, args.install_name, args.strip_signature)

    destination = Path(args.output) if args.output else source
    destination.write_bytes(result)
    try:
        destination.chmod(source.stat().st_mode)
    except OSError:
        pass
    print(f"已注入: {destination} ({len(data)} -> {len(result)} 字节)")
    return 0


if __name__ == "__main__":
    sys.exit(main())