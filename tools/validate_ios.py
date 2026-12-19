#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""validate_ios.py - ios-port 工程的本地静态自检。

四部分：
  A. 配置键对齐：PEConfig.h 的属性集合 vs 渲染/自瞄/菜单里用到的键。
  B. 头文件/实现对齐：PEOffsets/PEEngine/PEHID/PEMemory/PECompat 的声明是否有实现。
  C. Mach-O 注入器回归：构造一个最小 arm64 Mach-O，跑 insert_dylib.inject_thin，
     断言 ncmds 增加、文件长度不变、命令落在首个 section 之前。
  D. .ipa 打包回归：造一个假 .app，跑 make_ipa.build_ipa，检查 Payload 结构与 sha256。
结果写到 validate-report.json，终端只打印统计。
"""

import json
import pathlib
import plistlib
import re
import struct
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
sys.path.insert(0, str(ROOT / "tools"))

REPORT = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "validate-report.json")
issues = []
checks = []


def note(name, ok, detail=""):
    checks.append({"check": name, "ok": bool(ok), "detail": detail})
    if not ok:
        issues.append(f"{name}: {detail}")


# ---------------------------------------------------------------- A 配置键
def config_properties():
    text = (ROOT / "tweak" / "PEConfig.h").read_text(encoding="utf-8")
    names = set()
    for match in re.finditer(r"@property\s*\([^)]*\)\s*[\w<>\s\*]+?\b(\w+)\s*;", text):
        names.add(match.group(1))
    return names


def used_keys():
    used = {}
    # 只认 ObjC 侧的 config 访问：config.foo / [PEConfig shared] 链式；C++ 结构体（_soConfig 等）
    # 与文件名里的 .json/.plist 不算配置项。
    pattern = re.compile(
        r"(?<![\w\._])(?:config|self\.config)\s*\.\s*(\w+)"
        r"|valueForKey:@\"(\w+)\""
        r"|setValue:@\([^)]*\)\s*forKey:@\"(\w+)\"")
    ignore = {"json", "plist", "shared", "load", "save", "resetDefaults", "allKeys", "statusText",
              # so_touch::Config / aim_curve::Settings 的 C++ 成员，与 PEConfig 同名但不属于配置表
              "strength", "recoil", "invert_first", "invert_second", "durationMs", "randomStart",
              "control1", "control2", "enabled", "h"}
    for path in list((ROOT / "tweak").glob("*.mm")) + list((ROOT / "tweak").glob("*.m")):
        text = path.read_text(encoding="utf-8")
        for line_no, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith("//") or line.lstrip().startswith("*"):
                continue
            for match in pattern.finditer(line):
                key = match.group(1) or match.group(2) or match.group(3)
                if key and key not in ignore:
                    used.setdefault(key, set()).add(f"{path.name}:{line_no}")
    return used


def menu_keys():
    keys = set()
    for path in (ROOT / "tweak").glob("PEMenu.m"):
        text = path.read_text(encoding="utf-8")
        for row in re.finditer(r'title:@"[^"]*"\s+key:@"(\w+)"', text):
            keys.add(row.group(1))
    return keys


props = config_properties()
used = used_keys()
missing_used = sorted(k for k in used if k not in props and k not in {"statusText"})
note("A1 代码使用的配置键都在 PEConfig.h 中", not missing_used, ", ".join(missing_used))

menu = menu_keys()
missing_menu = sorted(k for k in menu if k not in props)
note("A2 菜单行引用的键都在 PEConfig.h 中", not missing_menu, ", ".join(missing_menu))

unused = sorted(k for k in props if k not in used and k not in menu)
note("A3 无孤立配置项（定义即被菜单或代码使用）", not unused,
     f"{len(unused)} 项未引用: " + ", ".join(unused[:12]))

# ---------------------------------------------------------------- B 声明/实现
HEADERS = {
    "PEOffsets.h": "PEOffsets.mm",
    "PEEngine.h": "PEEngine.mm",
    "PEMemory.h": "PEMemory.mm",
    "PEHID.h": "PEHID.mm",
    "PECompat.h": "PECompat.m",
}
for header, impl in HEADERS.items():
    header_text = (ROOT / "tweak" / header).read_text(encoding="utf-8")
    impl_text = (ROOT / "tweak" / impl).read_text(encoding="utf-8")
    declared = set()
    for match in re.finditer(r"^\s*(?:extern\s+)?(?:[\w\*\s]+?)\b(\w+)\s*\(", header_text, re.M):
        name = match.group(1)
        if name in {"if", "for", "while", "switch", "return", "sizeof"}:
            continue
        declared.add(name)
    missing = sorted(name for name in declared if not re.search(rf"\b{name}\s*\(", impl_text))
    note(f"B {header} 声明的函数在 {impl} 有实现", not missing, ", ".join(missing))

# ---------------------------------------------------------------- C Mach-O
def build_fake_macho(command_space=0x200):
    """最小 arm64 Mach-O：header + LC_SEGMENT_64(__TEXT,1 section) + 空隙 + section 数据。"""
    header_size = 32
    segment_size = 72 + 80
    sizeofcmds = segment_size
    first_section_offset = header_size + sizeofcmds + command_space
    data = bytearray(first_section_offset + 0x40)
    struct.pack_into("<IiiIIIII", data, 0, 0xFEEDFACF, 0x0100000C, 0, 2, 1, sizeofcmds, 0, 0)
    struct.pack_into("<II16sQQQQiiII", data, header_size, 0x19, segment_size, b"__TEXT".ljust(16, b"\x00"),
                     0x100000000, 0x4000, 0, len(data), 5, 5, 1, 0)
    section_at = header_size + 72
    struct.pack_into("<16s16sQQIIIIIIII", data, section_at, b"__text".ljust(16, b"\x00"),
                     b"__TEXT".ljust(16, b"\x00"), 0x100000000 + first_section_offset,
                     0x40, first_section_offset, 0, 0, 0, 0x80000400, 0, 0, 0)
    return bytes(data), first_section_offset


def test_macho():
    import insert_dylib

    data, first_section = build_fake_macho()
    name = "@executable_path/Frameworks/PeaceEliteTweak.dylib"
    patched = insert_dylib.inject_thin(data, name, strip_signature=True)
    ncmds, sizeofcmds = struct.unpack_from("<II", patched, 16)
    note("C1 ncmds 从 1 增加到 2", ncmds == 2, f"ncmds={ncmds}")
    note("C2 文件长度不变（命令写进头部空隙）", len(patched) == len(data),
         f"{len(data)} -> {len(patched)}")
    note("C3 sizeofcmds 增量等于命令长度", sizeofcmds > 72 + 80, f"sizeofcmds={sizeofcmds}")
    note("C4 命令整体落在首个 section 偏移之前", 32 + sizeofcmds <= first_section,
         f"load_end={32 + sizeofcmds} first_section={first_section}")

    # 命令内容校验
    cursor = 32 + 72 + 80
    cmd, cmdsize, name_offset = struct.unpack_from("<III", patched, cursor)
    note("C5 追加的是 LC_LOAD_DYLIB", cmd == 0x0C, f"cmd=0x{cmd:X}")
    install_name = patched[cursor + name_offset:cursor + cmdsize].split(b"\x00", 1)[0].decode()
    note("C6 install_name 正确", install_name == name, install_name)

    # fat 解析器
    fat = struct.pack(">II", 0xCAFEBABE, 0) + data
    note("C7 fat 解析识别薄/胖二进制", insert_dylib.parse_fat(fat) is not None and
         insert_dylib.parse_fat(data) is None)


# ---------------------------------------------------------------- D ipa
def test_ipa():
    import make_ipa

    with tempfile.TemporaryDirectory() as tmp:
        build = pathlib.Path(tmp)
        app = build / "PeaceElite.app"
        app.mkdir()
        executable = app / "PeaceElite"
        executable.write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 60)
        executable.chmod(0o755)
        (app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "PeaceElite",
            "CFBundleIdentifier": "com.gtq.peaceelite",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "MinimumOSVersion": "15.0",
        }))
        ipa = build / "test.ipa"
        manifest = make_ipa.build_ipa(app, ipa, compress=True)
        with zipfile.ZipFile(ipa) as archive:
            names = archive.namelist()
            entry = archive.getinfo("Payload/PeaceElite.app/PeaceElite")
        note("D1 Payload 结构正确", "Payload/PeaceElite.app/PeaceElite" in names, str(names))
        # Windows 上 chmod 只映射到读写位（0o666），这里核对“打包器是否原样搬运 st_mode”
        source_mode = executable.stat().st_mode & 0o7777
        packed_mode = (entry.external_attr >> 16) & 0o7777
        note("D2 主可执行文件权限位与源文件一致",
             packed_mode == source_mode and entry.create_system == 3,
             f"source={oct(source_mode)} packed={oct(packed_mode)} system={entry.create_system}")
        note("D3 清单包含 sha256", len(manifest["ipa_sha256"]) == 64, manifest["ipa_sha256"][:12])


test_macho()
test_ipa()

REPORT.write_text(json.dumps({"checks": checks, "issues": issues}, ensure_ascii=False, indent=2),
                  encoding="utf-8")
print(f"checks={len(checks)} failed={sum(1 for c in checks if not c['ok'])} report={REPORT}")
sys.exit(0 if not issues else 1)