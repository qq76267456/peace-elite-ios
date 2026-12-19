#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""verify_products.py - 产物校验器（纯 Python，跨平台）。

构建完先跑这个，确认手里三个东西都是对的：
  1. PeaceEliteTweak.dylib：arm64、filetype=MH_DYLIB、install_name 指向
     @executable_path/Frameworks/PeaceEliteTweak.dylib、带 LC_CODE_SIGNATURE。
  2. 启动器 .ipa：Payload 下有 .app、Info.plist 的 CFBundleIdentifier 正确、
     主可执行是 arm64 且带签名。
  3. 注入版游戏 .ipa（可选）：主二进制里能找到指向 PeaceEliteTweak.dylib 的
     LC_LOAD_DYLIB，并且 Frameworks/ 里确实放了 dylib。

用法：
  python tools/verify_products.py build/PeaceEliteTweak.dylib \
      build/PeaceEliteLauncher.ipa build/和平精英-光头强AI.ipa
  python tools/verify_products.py --selftest      # 不依赖真实产物，验证解析逻辑
"""

import argparse
import json
import plistlib
import struct
import sys
import tempfile
import zipfile
from pathlib import Path

MH_MAGIC = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

MH_DYLIB = 6
MH_EXECUTE = 2
CPU_ARM64 = 0x0100000C

LC_REQ_DYLD = 0x80000000
LC_ID_DYLIB = 0x0D
LC_LOAD_DYLIB = 0x0C | LC_REQ_DYLD
LC_LOAD_DYLIB_PLAIN = 0x0C
LC_CODE_SIGNATURE = 0x1D

RESULTS = []


def record(name, ok, detail=""):
    RESULTS.append({"check": name, "ok": bool(ok), "detail": str(detail)})


def slices(data: bytes):
    """返回 [(cputype, filetype, blob)]，fat 与 thin 都展开。"""
    if len(data) < 8:
        return []
    big = struct.unpack_from(">I", data, 0)[0]
    if big not in (FAT_MAGIC, FAT_MAGIC_64):
        header = struct.unpack_from("<I", data, 0)[0]
        if header in (MH_MAGIC, MH_MAGIC_64):
            return [parse_thin(data)]
        return []
    count = struct.unpack_from(">I", data, 4)[0]
    entry_fmt, entry_size = (">IIIII", 20) if big == FAT_MAGIC else (">IIQQII", 32)
    out = []
    for index in range(count):
        fields = struct.unpack_from(entry_fmt, data, 8 + index * entry_size)
        offset, size = fields[2], fields[3]
        out.append(parse_thin(data[offset:offset + size]))
    return out


def parse_thin(blob: bytes) -> dict:
    magic = struct.unpack_from("<I", blob, 0)[0]
    is64 = magic == MH_MAGIC_64
    header_fmt = "<IiiIIIII" if is64 else "<IiiIIII"
    header_size = 32 if is64 else 28
    _, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags = struct.unpack_from(header_fmt, blob, 0)[:7]
    commands = {}
    cursor = header_size
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", blob, cursor)
        commands.setdefault(cmd & ~LC_REQ_DYLD, []).append(blob[cursor:cursor + cmdsize])
        cursor += cmdsize
    return dict(cputype=cputype, cpusubtype=cpusubtype, filetype=filetype, commands=commands,
                ncmds=ncmds, sizeofcmds=sizeofcmds, is64=is64)


def dylib_name(command: bytes) -> str:
    if len(command) < 24:
        return ""
    name_offset = struct.unpack_from("<I", command, 8)[0]
    return command[name_offset:].split(b"\x00", 1)[0].decode("utf-8", "replace")


def archive_slices(archive: zipfile.ZipFile, member: str):
    return slices(archive.read(member))


def verify_dylib(path: Path):
    data = path.read_bytes()
    parts = slices(data)
    record(f"{path.name} 可解析为 Mach-O", bool(parts), f"{len(parts)} 个切片")
    for part in parts:
        record(f"{path.name} 架构为 arm64", part["cputype"] == CPU_ARM64, hex(part["cputype"]))
        record(f"{path.name} 类型为 MH_DYLIB", part["filetype"] == MH_DYLIB, part["filetype"])
        names = [dylib_name(cmd) for cmd in part["commands"].get(LC_ID_DYLIB, [])]
        record(f"{path.name} install_name 指向 Frameworks/PeaceEliteTweak.dylib",
               any(name.endswith("Frameworks/PeaceEliteTweak.dylib") for name in names), names)
        record(f"{path.name} 已签名", bool(part["commands"].get(LC_CODE_SIGNATURE)),
               f"{len(part['commands'].get(LC_CODE_SIGNATURE, []))} 条 LC_CODE_SIGNATURE")


def verify_launcher_ipa(path: Path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        apps = sorted({name.split("/")[1] for name in names if name.startswith("Payload/") and ".app/" in name})
        record(f"{path.name} 含 Payload/*.app", bool(apps), apps)
        if not apps:
            return
        app = apps[0]
        info_member = f"Payload/{app}/Info.plist"
        record(f"{path.name} 含 Info.plist", info_member in names)
        if info_member in names:
            info = plistlib.loads(archive.read(info_member))
            record(f"{path.name} bundle id 为 com.gtq.peaceelite",
                   info.get("CFBundleIdentifier") == "com.gtq.peaceelite", info.get("CFBundleIdentifier"))
            executable = info.get("CFBundleExecutable", "")
            member = f"Payload/{app}/{executable}"
            record(f"{path.name} 主可执行存在", member in names, member)
            if member in names:
                for part in archive_slices(archive, member):
                    record(f"{path.name} 主可执行 arm64", part["cputype"] == CPU_ARM64, hex(part["cputype"]))
                    record(f"{path.name} 主可执行是 MH_EXECUTE", part["filetype"] == MH_EXECUTE, part["filetype"])
                    record(f"{path.name} 主可执行已签名", bool(part["commands"].get(LC_CODE_SIGNATURE)))
        dylib_member = f"Payload/{app}/Frameworks/PeaceEliteTweak.dylib"
        record(f"{path.name} Frameworks/ 内置 dylib", dylib_member in names, dylib_member)


def verify_injected_ipa(path: Path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        apps = sorted({name.split("/")[1] for name in names if name.startswith("Payload/") and ".app/" in name})
        record(f"{path.name} 含 Payload/*.app", bool(apps), apps)
        if not apps:
            return
        app = apps[0]
        info = plistlib.loads(archive.read(f"Payload/{app}/Info.plist"))
        executable = info.get("CFBundleExecutable", "")
        member = f"Payload/{app}/{executable}"
        if member not in names:
            record(f"{path.name} 主可执行存在", False, member)
            return
        found = False
        for part in archive_slices(archive, member):
            for command in part["commands"].get(LC_LOAD_DYLIB_PLAIN, []) + part["commands"].get(LC_LOAD_DYLIB, []):
                if dylib_name(command).endswith("PeaceEliteTweak.dylib"):
                    found = True
            record(f"{path.name} 主二进制为 arm64", part["cputype"] == CPU_ARM64, hex(part["cputype"]))
        record(f"{path.name} 主二进制带 LC_LOAD_DYLIB -> PeaceEliteTweak.dylib", found)
        record(f"{path.name} Frameworks/ 内置 dylib",
               f"Payload/{app}/Frameworks/PeaceEliteTweak.dylib" in names)


def selftest():
    """构造最小 Mach-O，验证解析路径与判定逻辑。"""
    def build(filetype, cputype=CPU_ARM64, add_id_dylib=False, add_signature=True):
        commands = b""
        ncmds = 0
        if add_id_dylib:
            name = b"@executable_path/Frameworks/PeaceEliteTweak.dylib\x00"
            cmdsize = (24 + len(name) + 7) & ~7
            commands += struct.pack("<IIIIII", LC_ID_DYLIB, cmdsize, 24, 2, 0x10000, 0x10000)
            commands += name.ljust(cmdsize - 24, b"\x00")
            ncmds += 1
        if add_signature:
            commands += struct.pack("<IIII", LC_CODE_SIGNATURE, 16, 0x800, 0x40)
            ncmds += 1
        header = struct.pack("<IiiIIIII", MH_MAGIC_64, cputype, 0, filetype, ncmds, len(commands), 0, 0)
        return header + commands + b"\x00" * 0x40

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        dylib = root / "PeaceEliteTweak.dylib"
        dylib.write_bytes(build(MH_DYLIB, add_id_dylib=True))
        verify_dylib(dylib)

        app = root / "PeaceElite.app"
        (app / "Frameworks").mkdir(parents=True)
        (app / "PeaceElite").write_bytes(build(MH_EXECUTE))
        (app / "Frameworks" / "PeaceEliteTweak.dylib").write_bytes(build(MH_DYLIB, add_id_dylib=True))
        (app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.gtq.peaceelite", "CFBundleExecutable": "PeaceElite"}))
        ipa = root / "launcher.ipa"
        with zipfile.ZipFile(ipa, "w") as archive:
            for path in app.rglob("*"):
                if path.is_file():
                    archive.write(path, f"Payload/{app.name}/{path.relative_to(app).as_posix()}")
        verify_launcher_ipa(ipa)

        # 注入版：主二进制带 LC_LOAD_DYLIB
        game_app = root / "Game.app"
        (game_app / "Frameworks").mkdir(parents=True)
        name_bytes = b"@executable_path/Frameworks/PeaceEliteTweak.dylib\x00"
        dylib_cmdsize = (24 + len(name_bytes) + 7) & ~7
        loader = struct.pack("<IIIIII", LC_LOAD_DYLIB_PLAIN, dylib_cmdsize, 24, 2, 0x10000, 0x10000)
        body = loader + name_bytes.ljust(dylib_cmdsize - 24, b"\x00")
        header = struct.pack("<IiiIIIII", MH_MAGIC_64, CPU_ARM64, 0, MH_EXECUTE, 2, len(body) + 16, 0, 0)
        (game_app / "ShadowTrackerExtra").write_bytes(header + body + struct.pack("<IIII", LC_CODE_SIGNATURE, 16, 0x900, 0x40) + b"\x00" * 0x40)
        (game_app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.tencent.tmgp.pubgmhd", "CFBundleExecutable": "ShadowTrackerExtra"}))
        (game_app / "Frameworks" / "PeaceEliteTweak.dylib").write_bytes(build(MH_DYLIB, add_id_dylib=True))
        game_ipa = root / "game.ipa"
        with zipfile.ZipFile(game_ipa, "w") as archive:
            for path in game_app.rglob("*"):
                if path.is_file():
                    archive.write(path, f"Payload/{game_app.name}/{path.relative_to(game_app).as_posix()}")
        verify_injected_ipa(game_ipa)


def main(argv=None):
    parser = argparse.ArgumentParser(description="校验 iOS 产物（dylib / 启动器 ipa / 注入版 ipa）")
    parser.add_argument("paths", nargs="*", help="产物路径")
    parser.add_argument("--selftest", action="store_true", help="用构造的 Mach-O 自检解析逻辑")
    parser.add_argument("--json", help="把结果写成 json")
    args = parser.parse_args(argv)

    if args.selftest:
        selftest()
    else:
        if not args.paths:
            parser.error("给出至少一个产物路径，或使用 --selftest")
        for item in args.paths:
            path = Path(item)
            if not path.is_file():
                record(f"{path.name} 存在", False, str(path))
                continue
            suffix = path.suffix.lower()
            if suffix == ".dylib":
                verify_dylib(path)
            elif suffix == ".ipa":
                if "Launch" in path.name or "launcher" in path.name.lower():
                    verify_launcher_ipa(path)
                else:
                    verify_injected_ipa(path)
            else:
                record(f"{path.name} 类型已知", False, suffix)

    failed = [row for row in RESULTS if not row["ok"]]
    for row in RESULTS:
        print(("PASS " if row["ok"] else "FAIL ") + row["check"] + (f"  [{row['detail']}]" if row["detail"] else ""))
    print(f"总计 {len(RESULTS)} 项，失败 {len(failed)} 项")
    if args.json:
        Path(args.json).write_text(json.dumps(RESULTS, ensure_ascii=False, indent=2), encoding="utf-8")
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
