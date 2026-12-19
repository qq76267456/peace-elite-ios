#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""codesign_adhoc.py - 给裸 dylib 补 ad-hoc 代码签名（LC_CODE_SIGNATURE）。

为什么需要：
  iOS 的 amfi 在内核加载 Mach-O 时要求存在有效签名槽位。ld64.lld 交叉编译出来的
  dylib 没有 LC_CODE_SIGNATURE，TrollFools 若只做 insert_dylib + 重签主二进制、
  不单独签 Frameworks 下的 dylib，进程就会在 dyld 阶段直接 exit —— 表现就是“注入了
  一点开就闪退”。这里自己把 CodeDirectory 补上，消除这个变量。

实现要点：
  * CodeDirectory 版本 0x20400（iOS 12+ 通用），hashType=2 (SHA256)，pageSize=12 (4096)；
  * flags=CS_ADHOC(0x2)，无 entitlements（TrollStore 环境不需要）；
  * code slot 按页倒序写入（slot 0 = 最后一页）；
  * 签名 blob 追加到文件尾，同步扩展 __LINKEDIT 的 filesize/vmsize；
  * LC_CODE_SIGNATURE 塞进 header 区空闲字节，更新 ncmds/sizeofcmds。

用法：
  python3 tools/codesign_adhoc.py build/PeaceEliteTweak.dylib
  python3 tools/codesign_adhoc.py a.dylib b.dylib --ident com.gtq.peaceelite
"""

import argparse
import hashlib
import struct
import sys
from pathlib import Path

LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_ID_DYLIB = 0xD

CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSSLOT_CODEDIRECTORY = 0
CS_ADHOC = 0x2
PAGE = 4096
PAGE_LOG2 = 12
HASH_LEN = 32
CD_VERSION = 0x20400
CD_HEADER = 88  # 0x20400 头部长度


def parse_header(data):
    (magic, cputype, cpusub, ftype, ncmds, sizeofcmds, flags, _res) = struct.unpack_from(
        "<IiiIIIII", data, 0
    )
    if magic != 0xFEEDFACF:
        raise SystemExit("不是 64 位 Mach-O")
    return {
        "cputype": cputype,
        "cpusub": cpusub,
        "ftype": ftype,
        "ncmds": ncmds,
        "sizeofcmds": sizeofcmds,
        "flags": flags,
    }


def walk_commands(data, ncmds):
    off = 32
    out = []
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        out.append((cmd, cmdsize, off))
        off += cmdsize
    return out


def segment_info(data, off):
    segname = data[off + 8: off + 24].split(b"\x00")[0].decode()
    (vmaddr, vmsize, fileoff, filesize) = struct.unpack_from("<QQQQ", data, off + 24)
    (maxprot, initprot) = struct.unpack_from("<ii", data, off + 56)
    nsects = struct.unpack_from("<I", data, off + 64)[0]
    segflags = struct.unpack_from("<I", data, off + 64)[0]
    ncmds_skip = struct.unpack_from("<iiI", data, off + 56)
    return {
        "name": segname,
        "vmaddr": vmaddr,
        "vmsize": vmsize,
        "fileoff": fileoff,
        "filesize": filesize,
        "maxprot": maxprot,
        "initprot": initprot,
        "nsects": struct.unpack_from("<I", data, off + 64)[0],
        "flags": struct.unpack_from("<I", data, off + 68)[0],
        "cmd_off": off,
    }


def lowest_section_offset(data, ncmds):
    """header 之后第一个 section 的数据偏移，决定还能塞多少个 load command。"""
    best = None
    for cmd, cmdsize, off in walk_commands(data, ncmds):
        if cmd != LC_SEGMENT_64:
            continue
        nsects = struct.unpack_from("<I", data, off + 64)[0]
        sect = off + 72
        for _ in range(nsects):
            flags = struct.unpack_from("<I", data, sect + 64)[0]
            size = struct.unpack_from("<Q", data, sect + 40)[0]
            offset = struct.unpack_from("<I", data, sect + 48)[0]
            if size and offset and not (flags & 0xFF000000):
                if best is None or offset < best:
                    best = offset
            sect += 80
    return best


def build_codedirectory(ident, code_limit, pages, exec_seg=(0, 0)):
    ident_bytes = ident.encode("utf-8") + b"\x00"
    n_code = len(pages)
    hash_offset = CD_HEADER + len(ident_bytes)
    length = hash_offset + n_code * HASH_LEN
    hdr = bytearray(CD_HEADER)
    struct.pack_into(
        ">IIIIIIIIIBBBB",
        hdr,
        0,
        CSMAGIC_CODEDIRECTORY,
        length,
        CD_VERSION,
        CS_ADHOC,
        hash_offset,
        CD_HEADER,
        0,
        n_code,
        code_limit,
        HASH_LEN,
        2,       # SHA256
        0,       # platform
        PAGE_LOG2,
    )
    # offset 48: teamOffset(4) spare3(4) codeLimit64(8)；offset 64: execSegBase/Limit/Flags(8+8+8)
    struct.pack_into(">IIQ", hdr, 48, 0, 0, 0)
    struct.pack_into(">QQQ", hdr, 64, exec_seg[0], exec_seg[1], 0)
    body = bytes(hdr) + ident_bytes + b"".join(pages)
    assert len(body) == length, (len(body), length)
    return body


def superblob(cd):
    total = 12 + 8 + len(cd)
    out = bytearray()
    out += struct.pack(">III", CSMAGIC_EMBEDDED_SIGNATURE, total, 1)
    out += struct.pack(">II", CSSLOT_CODEDIRECTORY, 12 + 8)
    out += cd
    return bytes(out)


def sign(path, ident):
    data = bytearray(path.read_bytes())
    hdr = parse_header(data)
    cmds = walk_commands(data, hdr["ncmds"])

    for cmd, cmdsize, off in cmds:
        if cmd == LC_CODE_SIGNATURE:
            print(f"[跳过] {path.name} 已有 LC_CODE_SIGNATURE")
            return True

    limit = lowest_section_offset(data, hdr["ncmds"])
    need = hdr["sizeofcmds"] + 16
    if limit is None or need > limit:
        print(f"[失败] {path.name} header 区放不下 LC_CODE_SIGNATURE（需要 {need}，上限 {limit}）")
        return False

    # 找 __LINKEDIT，签名 blob 接在文件尾
    linkedit = None
    id_name = None
    for cmd, cmdsize, off in cmds:
        if cmd == LC_SEGMENT_64:
            info = segment_info(data, off)
            if info["name"] == "__LINKEDIT":
                linkedit = info
        elif cmd == LC_ID_DYLIB:
            nameoff = struct.unpack_from("<I", data, off + 8)[0]
            id_name = data[off + nameoff: data.index(b"\x00", off + nameoff)].decode()
    if linkedit is None:
        print(f"[失败] {path.name} 没有 __LINKEDIT")
        return False

    ident = ident or id_name or path.stem
    code_limit = (len(data) + 15) & ~15
    data.extend(b"\x00" * (code_limit - len(data)))

    pages = []
    for start in range(0, code_limit, PAGE):
        chunk = bytes(data[start: start + PAGE])
        if len(chunk) < PAGE:
            chunk = chunk + b"\x00" * (PAGE - len(chunk))
        pages.append(hashlib.sha256(chunk).digest())
    pages.reverse()  # slot 0 = 最后一页

    blob = superblob(build_codedirectory(ident, code_limit, pages))
    blob_off = (len(data) + 15) & ~15
    data.extend(b"\x00" * (blob_off - len(data)))
    data.extend(blob)

    # 扩展 __LINKEDIT
    new_filesize = blob_off + len(blob) - linkedit["fileoff"]
    new_vmsize = (new_filesize + PAGE - 1) & ~(PAGE - 1)
    # LC_SEGMENT_64: vmaddr@+24 vmsize@+32 fileoff@+40 filesize@+48
    struct.pack_into("<Q", data, linkedit["cmd_off"] + 32, new_vmsize)
    struct.pack_into("<Q", data, linkedit["cmd_off"] + 48, new_filesize)

    # 追加 LC_CODE_SIGNATURE
    lc_off = 32 + hdr["sizeofcmds"]
    struct.pack_into("<IIII", data, lc_off, LC_CODE_SIGNATURE, 16, blob_off, len(blob))
    struct.pack_into("<II", data, 16, hdr["ncmds"] + 1, hdr["sizeofcmds"] + 16)

    path.write_bytes(bytes(data))
    print(
        f"[签名] {path.name} ident={ident} codeLimit=0x{code_limit:X} "
        f"slots={len(pages)} blob=0x{blob_off:X}+{len(blob)} 总字节={len(data)}"
    )
    return True


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--ident", default=None, help="CodeDirectory identifier，默认用 LC_ID_DYLIB")
    args = ap.parse_args(argv)
    ok = True
    for p in args.paths:
        path = Path(p)
        if not path.is_file():
            print(f"[失败] 找不到 {path}")
            ok = False
            continue
        ok = sign(path, args.ident) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())