#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""make_ipa.py - 把 .app 目录打成可安装的 .ipa，并输出校验清单。

流程（与 TrollStore 的分发方式一致）：
  Payload/<Name>.app  ->  zip（保留可执行位）  ->  <Name>.ipa
清单里记录每个可执行文件的 sha256 与权限，方便真机上核对注入库版本。
"""

import argparse
import hashlib
import json
import os
import plistlib
import stat
import sys
import time
import zipfile
from pathlib import Path


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_app(app_dir: Path) -> dict:
    info_path = app_dir / "Info.plist"
    if not info_path.is_file():
        raise SystemExit(f"缺少 Info.plist: {app_dir}")
    with info_path.open("rb") as handle:
        info = plistlib.load(handle)
    executable_name = info.get("CFBundleExecutable")
    if not executable_name:
        raise SystemExit("Info.plist 缺少 CFBundleExecutable")
    executable = app_dir / executable_name
    if not executable.is_file():
        raise SystemExit(f"缺少主可执行文件: {executable}")
    if not os.access(executable, os.X_OK):
        raise SystemExit(f"主可执行文件没有执行权限: {executable}")
    if not info.get("CFBundleIdentifier"):
        raise SystemExit("Info.plist 缺少 CFBundleIdentifier")
    return info


def collect(app_dir: Path):
    entries = []
    for path in sorted(app_dir.rglob("*")):
        if path.is_dir():
            continue
        relative = path.relative_to(app_dir).as_posix()
        mode = stat.S_IMODE(path.stat().st_mode)
        entries.append(dict(path=path, name=relative, mode=mode, sha256=sha256_file(path)))
    return entries


def build_ipa(app_dir: Path, output: Path, compress: bool) -> dict:
    info = validate_app(app_dir)
    entries = collect(app_dir)
    output.parent.mkdir(parents=True, exist_ok=True)
    mode = zipfile.ZIP_DEFLATED if compress else zipfile.ZIP_STORED
    with zipfile.ZipFile(output, "w", mode) as archive:
        for entry in entries:
            arcname = f"Payload/{app_dir.name}/{entry['name']}"
            info_zip = zipfile.ZipInfo(arcname, date_time=time.localtime(entry["path"].stat().st_mtime)[:6])
            info_zip.compress_type = mode
            info_zip.external_attr = (entry["mode"] | stat.S_IFREG) << 16
            info_zip.create_system = 3
            with entry["path"].open("rb") as handle:
                archive.writestr(info_zip, handle.read())
    manifest = dict(
        ipa=str(output),
        ipa_sha256=sha256_file(output),
        ipa_size=output.stat().st_size,
        bundle_id=info.get("CFBundleIdentifier"),
        bundle_version=info.get("CFBundleShortVersionString"),
        build_version=info.get("CFBundleVersion"),
        minimum_os=info.get("MinimumOSVersion"),
        executable=info.get("CFBundleExecutable"),
        files=[dict(name=e["name"], mode=oct(e["mode"]), sha256=e["sha256"]) for e in entries],
    )
    return manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description="打包 .app 为 .ipa")
    parser.add_argument("--app", required=True, help="已组装好的 .app 目录")
    parser.add_argument("--output", "-o", required=True, help="输出的 .ipa 路径")
    parser.add_argument("--manifest", help="清单 json 路径，默认与 ipa 同名 .manifest.json")
    parser.add_argument("--store-only", action="store_true", help="不压缩（排查用）")
    args = parser.parse_args(argv)

    app_dir = Path(args.app).resolve()
    output = Path(args.output).resolve()
    manifest = build_ipa(app_dir, output, compress=not args.store_only)
    manifest_path = Path(args.manifest).resolve() if args.manifest else output.with_suffix(".manifest.json")
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"已生成 {output} ({manifest['ipa_size']} 字节)")
    print(f"sha256 {manifest['ipa_sha256']}")
    print(f"清单 {manifest_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())