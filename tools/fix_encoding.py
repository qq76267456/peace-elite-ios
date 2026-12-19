#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""修复 ios-port 下被 GBK 误解码过的源文件（乱码 -> 原文）。

判定：文件里出现典型乱码特征串（"锛","銆","鏃","鍧","鎺","祴","灏" ...）。
修复：把文本按 GBK 编码回原始字节，再按 UTF-8 解码；成功且不再含特征串才写回。
"""
import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
FEATURES = ["锛", "銆", "鏃", "鍧", "鎺", "祴", "灏", "娴", "鍐", "璁", "鎸",
            "囬", "寮", "妤", "妯", "璇", "绫", "鑳", "鍔", "鏄", "鍋", "鍊",
            "璺", "閲", "鏈", "鐨", "鏂", "鍓", "鍚", "鍦", "绋", "缃", "缂"]
SUFFIXES = {".h", ".m", ".mm", ".md", ".plist", ".py", ".json", ".txt"}


def flagged(text: str) -> bool:
    return any(feature in text for feature in FEATURES)


def repair(text: str):
    try:
        raw = text.encode("gbk")
    except UnicodeEncodeError:
        return None
    try:
        restored = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    if flagged(restored):
        return None
    return restored


def main() -> int:
    fixed, skipped = [], []
    for path in sorted(ROOT.rglob("*")):
        if path.is_dir() or (path.suffix not in SUFFIXES and path.name not in
                             {"Makefile", "entitlements"}):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            skipped.append((str(path), "非 UTF-8"))
            continue
        if not flagged(text):
            continue
        restored = repair(text)
        if restored is None:
            skipped.append((str(path.relative_to(ROOT)), "无法回译（可能混编）"))
            continue
        path.write_text(restored, encoding="utf-8", newline="\n")
        fixed.append(str(path.relative_to(ROOT)))
    print("已修复:", len(fixed))
    for item in fixed:
        print("  +", item)
    print("待手工处理:", len(skipped))
    for item in skipped:
        print("  !", item[0], item[1])
    return 0


if __name__ == "__main__":
    sys.exit(main())