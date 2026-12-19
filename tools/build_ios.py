#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""build_ios.py - 一条命令完成 iOS 侧产物：dylib + 启动器 app + 注入版 .ipa。

必须在 macOS 上执行（xcrun / clang / ldid 都在那边）。参数：

  python3 tools/build_ios.py --game-app /path/to/ShadowTrackerExtra.app \
      --output build --final-ipa build/和平精英-光头强AI.ipa

  --game-app 省略时只产出启动器 .ipa（不带注入的游戏本体）。
  --game-binary 显式指定主二进制；默认从 Info.plist 的 CFBundleExecutable 取。

脚本做的事，与 Android 侧 build_apk.py 的阶段一一对应：
  1. 编 jni 的等价物 —— tweak/*.mm -> PeaceEliteTweak.dylib
  2. 编 apk_launcher 的等价物 —— app/*.m -> PeaceElite.app
  3. ldid 签名（TrollStore 用无证书签名，靠 entitlements 授权）
  4. 可选：把 dylib 注入游戏主二进制并重签名整个 .app
  5. 打包 .ipa + 清单
"""

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TWEAK_DIR = ROOT / "tweak"
APP_DIR = ROOT / "app"
ENT_DIR = ROOT / "entitlements"

TWEAK_SOURCES = sorted([*TWEAK_DIR.glob("*.mm"), *TWEAK_DIR.glob("*.m")])
APP_SOURCES = sorted(APP_DIR.glob("*.m"))

TWEAK_SYSROOT_FLAGS = [
    "-std=gnu++20",
    "-fobjc-arc",
    "-O2",
    "-fvisibility=hidden",
    "-Wno-deprecated-declarations",
    "-Wno-nullability-completeness",
]

TWEAK_FRAMEWORKS = [
    "Foundation", "UIKit", "CoreGraphics", "CoreMotion", "QuartzCore", "IOKit", "Security",
]

BASE_FLAGS = [
    "-arch", "arm64",       # A11 及更早
    "-arch", "arm64e",      # A12 及以上（iPhone XS 之后）单独一条切片，缺了会在新机上装不上
    "-miphoneos-version-min=15.0",
    "-isysroot", None,       # 运行期填
    "-I", str(TWEAK_DIR),
]


class StepError(RuntimeError):
    pass


def run(command, **kwargs):
    printable = " ".join(str(part) for part in command)
    print(f"$ {printable}")
    result = subprocess.run([str(part) for part in command], **kwargs)
    if result.returncode != 0:
        raise StepError(f"命令失败（退出码 {result.returncode}）: {printable}")
    return result


def tool_path(name):
    located = shutil.which(name)
    if located:
        return located
    raise StepError(f"缺少工具 {name}，先安装 Xcode Command Line Tools 与 ldid")


def sdk_path():
    result = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"],
                            capture_output=True, text=True)
    if result.returncode != 0 or not result.stdout.strip():
        raise StepError("取不到 iphoneos SDK 路径，检查 xcode-select --install 与 Xcode 授权")
    return result.stdout.strip()


def compile_tweak(build_dir: Path, sdk: str) -> Path:
    if not TWEAK_SOURCES:
        raise StepError("tweak/ 下没有源码")
    output = build_dir / "PeaceEliteTweak.dylib"
    flags = list(BASE_FLAGS)
    flags[flags.index(None)] = sdk
    command = [tool_path("xcrun"), "clang++", "-dynamiclib", *flags, *TWEAK_SYSROOT_FLAGS]
    command += [f"-install_name", "@executable_path/Frameworks/PeaceEliteTweak.dylib"]
    command += [f"-current_version", "1.0.0", f"-compatibility_version", "1.0.0"]
    command += [str(source) for source in TWEAK_SOURCES]
    command += [f"-framework", "Foundation"]
    for framework in TWEAK_FRAMEWORKS[1:]:
        command += [f"-framework", framework]
    command += ["-o", str(output)]
    run(command)
    return output


def compile_app(build_dir: Path, sdk: str) -> Path:
    app_dir = build_dir / "PeaceElite.app"
    if app_dir.exists():
        shutil.rmtree(app_dir)
    app_dir.mkdir(parents=True)
    executable = app_dir / "PeaceElite"
    flags = list(BASE_FLAGS)
    flags[flags.index(None)] = sdk
    command = [tool_path("xcrun"), "clang", *flags, "-fobjc-arc", "-O2"]
    command += [str(source) for source in APP_SOURCES]
    command += ["-framework", "Foundation", "-framework", "UIKit"]
    command += ["-o", str(executable)]
    run(command)
    shutil.copy2(APP_DIR / "Info.plist", app_dir / "Info.plist")
    return app_dir


def sign(path: Path, entitlements: Path):
    ldid = tool_path("ldid")
    run([ldid, f"-S{entitlements}", str(path)])


def assemble_launcher(build_dir: Path, dylib: Path) -> Path:
    app_dir = build_dir / "PeaceElite.app"
    frameworks = app_dir / "Frameworks"
    frameworks.mkdir(exist_ok=True)
    shutil.copy2(dylib, frameworks / dylib.name)
    sign(frameworks / dylib.name, ENT_DIR / "tweak.entitlements")
    sign(app_dir / "PeaceElite", ENT_DIR / "app.entitlements")
    return app_dir


def inject_game(game_app: Path, dylib: Path, build_dir: Path) -> Path:
    target = build_dir / game_app.name
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(game_app, target)
    with (target / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    binary_name = info.get("CFBundleExecutable")
    binary = target / binary_name
    if not binary.is_file():
        raise StepError(f"找不到游戏主二进制 {binary}")
    python = sys.executable
    run([python, str(ROOT / "tools" / "insert_dylib.py"), "--strip-signature",
         "@executable_path/Frameworks/PeaceEliteTweak.dylib", str(binary)])
    frameworks = target / "Frameworks"
    frameworks.mkdir(exist_ok=True)
    shutil.copy2(dylib, frameworks / dylib.name)
    sign(binary, ENT_DIR / "game.entitlements")
    sign(frameworks / dylib.name, ENT_DIR / "tweak.entitlements")
    # 重签 app 内所有可执行 Mach-O（插件、扩展、Frameworks）
    for path in target.rglob("*"):
        if path.is_file() and os.access(path, os.X_OK):
            try:
                with path.open("rb") as handle:
                    magic = handle.read(4)
                if magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
                    sign(path, ENT_DIR / "game.entitlements")
            except OSError:
                continue
    return target


def main(argv=None):
    parser = argparse.ArgumentParser(description="编译并打包 iOS 注入版")
    parser.add_argument("--build-dir", default=str(ROOT / "build"))
    parser.add_argument("--game-app", help="原始游戏的 .app 目录（TrollStore 解包后的）")
    parser.add_argument("--output", "-o", default=None, help="最终 .ipa 路径")
    parser.add_argument("--skip-inject", action="store_true", help="只出启动器 ipa")
    args = parser.parse_args(argv)

    if sys.platform != "darwin":
        raise SystemExit("本脚本在 macOS 上执行：xcrun / ldid 属于 Xcode 工具链。"
                         "Windows 端只做源码、脚本与静态自检。")

    build_dir = Path(args.build_dir).resolve()
    build_dir.mkdir(parents=True, exist_ok=True)
    sdk = sdk_path()
    print(f"SDK: {sdk}")

    dylib = compile_tweak(build_dir, sdk)
    print(f"dylib: {dylib} ({dylib.stat().st_size} 字节)")

    app_dir = compile_app(build_dir, sdk)
    payload_app = assemble_launcher(build_dir, dylib)
    launcher_ipa = build_dir / "PeaceEliteLauncher.ipa"
    run([sys.executable, str(ROOT / "tools" / "make_ipa.py"),
         "--app", str(payload_app), "--output", str(launcher_ipa)])

    result = dict(launcher_ipa=str(launcher_ipa), dylib=str(dylib), game_ipa=None)
    if args.game_app and not args.skip_inject:
        injected = inject_game(Path(args.game_app).resolve(), dylib, build_dir)
        final_ipa = Path(args.output) if args.output else build_dir / "PeaceElite-Injected.ipa"
        run([sys.executable, str(ROOT / "tools" / "make_ipa.py"),
             "--app", str(injected), "--output", str(final_ipa)])
        result["game_ipa"] = str(final_ipa)

    summary = build_dir / "build-summary.json"
    summary.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except StepError as error:
        print(f"构建中断: {error}", file=sys.stderr)
        sys.exit(2)
