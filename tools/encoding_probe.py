#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""探针：检查 ios-port 源码里的中文是否被错误编码，并输出可读报告（写到文件）。"""
import json
import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
REPORT = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else "encoding-report.json")

FEATURES = ["锛", "銆", "鏃", "鍧", "鎺", "祴", "灏", "娴", "鍐", "璁", "鎸", "囬",
            "寮", "妤", "妯", "璇", "绫", "鑳", "鍔", "鏄", "鍋", "鍊", "璺", "閲",
            "鏈", "鐨", "鏂", "鍓", "鍚", "鍦", "绋", "缃", "缂", "瀹", "鐢", "鍒",
            "闄", "鐩", "鏍", "鎻", "鐐", "鍑", "鍙", "鍔", "涓", "绉", "鏁", "鎿"]
SUFFIXES = {".h", ".m", ".mm", ".md", ".plist", ".json", ".py", ".txt", ".entitlements"}


def main() -> int:
    rows = []
    for path in sorted(ROOT.rglob("*")):
        if path.is_dir():
            continue
        if path.suffix not in SUFFIXES and path.name not in {"Makefile"}:
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError) as error:
            rows.append({"file": str(path.relative_to(ROOT)), "status": f"读取失败 {error}"})
            continue
        hits = {feature: text.count(feature) for feature in FEATURES if feature in text}
        han = sum(1 for ch in text if 0x4E00 <= ord(ch) <= 0x9FFF)
        if hits:
            rows.append({
                "file": str(path.relative_to(ROOT)),
                "status": "疑似乱码",
                "hits": hits,
                "han": han,
                "sample": text[:120],
            })
        else:
            rows.append({"file": str(path.relative_to(ROOT)), "status": "正常", "han": han})
    REPORT.write_text(json.dumps(rows, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"报告写入 {REPORT}，共 {len(rows)} 个文件")
    return 0


if __name__ == "__main__":
    sys.exit(main())