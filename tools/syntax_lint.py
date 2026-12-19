#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""syntax_lint.py - Windows 端无 clang 时的轻量语法体检。

检查项：
  1. 括号/花括号配平（忽略字符串、字符常量、注释）；
  2. 明显的破坏痕迹：行内出现成对的英文引号包裹的表达式片段、`".12f` 之类；
  3. ObjC 方法 `- (T)name:` 在 .m/.mm 内的选择器片段缺失右括号；
  4. 头文件里 `@property` 行以 `;` 结束；
  5. 每个 .mm/.m 至少包含一次 `#import` 或 `#include`。
结果写 json。
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
REPORT = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else "lint-report.json")


def strip_non_code(text: str) -> str:
    """去掉注释、字符串、字符常量，方便配平统计。"""
    out = []
    index = 0
    length = len(text)
    while index < length:
        ch = text[index]
        if ch == "/" and index + 1 < length and text[index + 1] == "/":
            while index < length and text[index] != "\n":
                index += 1
        elif ch == "/" and index + 1 < length and text[index + 1] == "*":
            index += 2
            while index + 1 < length and not (text[index] == "*" and text[index + 1] == "/"):
                index += 1
            index += 2
        elif ch == '"':
            index += 1
            while index < length and text[index] != '"':
                index += 2 if text[index] == "\\" else 1
            index += 1
        elif ch == "'":
            index += 1
            while index < length and text[index] != "'":
                index += 2 if text[index] == "\\" else 1
            index += 1
        else:
            out.append(ch)
            index += 1
    return "".join(out)


def check_file(path: pathlib.Path):
    text = path.read_text(encoding="utf-8")
    code = strip_non_code(text)
    findings = []

    for opener, closer, label in (("{", "}", "花括号"), ("(", ")", "圆括号"), ("[", "]", "方括号")):
        delta = code.count(opener) - code.count(closer)
        if delta != 0:
            findings.append(f"{label}不配平: {opener}{closer} 差值 {delta}")

    for pattern, label in (
        (r'"[^"\n]*\.\d+f[^"\n]*"\s*\.', "疑似字符串吞掉了数字后缀表达式"),
        (r'\bif\s*\([^\n]*\)\s*\{[^}]*\}\s*else\s+if\s*\([^)]*$', "else if 条件行缺失右括号"),
        (r'@property[^\n;{]*\n\s*\n', "@property 行缺少分号"),
    ):
        for match in re.finditer(pattern, text, re.M):
            findings.append(f"{label}: {match.group(0)[:70]!r}")

    if path.suffix in {".m", ".mm"} and not re.search(r"^\s*#(import|include)", text, re.M):
        findings.append("缺少 #import/#include")

    # ObjC 方法签名：允许 `{` 同行，也允许签名跨多行、`{` 落在后续行（最多 6 行）。
    lines = text.splitlines()
    for index, line in enumerate(lines):
        stripped = line.strip()
        if not (stripped.startswith("- (") or stripped.startswith("+ (")):
            continue
        if stripped.endswith("{") or stripped.endswith(";"):
            continue
        joined = ""
        for lookahead in range(index, min(index + 6, len(lines))):
            joined += lines[lookahead]
            if "{" in lines[lookahead] or ";" in lines[lookahead]:
                break
        if "{" in joined or ";" in joined:
            continue
        findings.append(f"第 {index + 1} 行方法签名未以 {{ 或 ; 收尾: {stripped[:60]}")
    return findings


rows = []
for path in sorted((ROOT / "tweak").glob("*")) + sorted((ROOT / "app").glob("*")):
    if path.suffix not in {".h", ".m", ".mm"}:
        continue
    findings = check_file(path)
    rows.append({"file": str(path.relative_to(ROOT)), "findings": findings})

total = sum(len(row["findings"]) for row in rows)
REPORT.write_text(json.dumps({"files": rows, "total": total}, ensure_ascii=False, indent=2),
                  encoding="utf-8")
print(f"files={len(rows)} findings={total} report={REPORT}")
sys.exit(0 if total == 0 else 1)
