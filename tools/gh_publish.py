#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""gh_publish.py - 用 GitHub API（纯标准库）把 ios-port 推上去并跑 macOS runner。

流程：
  1. GET /user 校验 token，取账号名；
  2. POST /user/repos 建私有仓库（已存在则跳过）；
  3. 逐个文件 PUT /repos/{owner}/{repo}/contents/{path} 上传（已存在则带 sha 覆盖）；
  4. POST .../actions/workflows/ios-build.yml/dispatches 触发构建；
  5. 轮询 run 状态，完成后下载 artifact 解压到 build/ci/。

用法：
  set GH_TOKEN=ghp_xxx          # classic token，勾 repo + workflow
  python tools/gh_publish.py --repo peace-elite-ios
  python tools/gh_publish.py --repo peace-elite-ios --dry-run   # 只列清单，不联网
  python tools/gh_publish.py --repo peace-elite-ios --skip-push # 只触发并下载

退出码：0 全成功；1 有失败步骤；2 参数或环境问题。
"""

import argparse
import hashlib
import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
API = "https://api.github.com"
WORKFLOW = "ios-build.yml"
SKIP_DIRS = {"build", "__pycache__", ".git", "output"}
SKIP_SUFFIX = {".pyc", ".dSYM"}


def log(message):
    print(message, flush=True)


def collect_files():
    rows = []
    for path in sorted(ROOT.rglob("*")):
        if not path.is_file():
            continue
        parts = set(path.relative_to(ROOT).parts[:-1])
        if parts & SKIP_DIRS:
            continue
        if path.suffix in SKIP_SUFFIX:
            continue
        rows.append(path.relative_to(ROOT).as_posix())
    return rows


def request(method, url, token=None, payload=None, raw=False, accept=None):
    data = None
    headers = {"User-Agent": "peace-elite-ios-publisher", "Accept": accept or "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    last_error = ""
    for attempt in range(1, 6):
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=90) as response:
                body = response.read()
                if raw:
                    return response.status, body, dict(response.headers)
                return response.status, json.loads(body) if body else {}, dict(response.headers)
        except urllib.error.HTTPError as error:
            detail = error.read().decode("utf-8", "replace")
            if error.code in (500, 502, 503, 504):
                last_error = f"{error.code} {detail[:120]}"
            else:
                return error.code, {"error": detail}, {}
        except Exception as error:  # noqa: BLE001  网络抖动/连接被断
            last_error = f"{type(error).__name__}: {error}"
        log(f"[重试] {method} {url} 第 {attempt} 次失败：{last_error[:120]}")
        time.sleep(2 * attempt)
    return 599, {"error": last_error}, {}


def ensure_repo(token, owner, repo, private=True):
    status, body, _ = request("GET", f"{API}/repos/{owner}/{repo}", token)
    if status == 200:
        log(f"[仓库] 已存在：{owner}/{repo}")
        return True
    if status not in (404,):
        log(f"[仓库] 查询异常 {status}: {body.get('error', '')[:200]}")
        return False
    status, body, _ = request("POST", f"{API}/user/repos", token,
                             {"name": repo, "private": private, "auto_init": True,
                              "description": "peace elite ios port (source only)"})
    if status in (200, 201):
        log(f"[仓库] 已创建：{owner}/{repo}（private={private}）")
        time.sleep(3)
        return True
    log(f"[仓库] 创建失败 {status}: {body.get('error', '')[:200]}")
    return False


def upload_files(token, owner, repo, files, branch="main"):
    ok = 0
    skipped = 0
    for index, relative in enumerate(files, 1):
        local = ROOT / relative
        data = local.read_bytes()
        digest = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
        url = f"{API}/repos/{owner}/{repo}/contents/{urllib.parse.quote(relative)}"
        status, body, _ = request("GET", f"{url}?ref={branch}", token)
        if status == 200 and isinstance(body, dict) and body.get("sha") == digest:
            skipped += 1
            ok += 1
            log(f"[跳过] {index}/{len(files)} {relative}（内容一致）")
            continue
        content = base64.b64encode(data).decode("ascii")
        payload = {"message": f"add {relative}", "content": content, "branch": branch}
        if status == 200 and isinstance(body, dict) and body.get("sha"):
            payload["sha"] = body["sha"]
        status, body, _ = request("PUT", url, token, payload)
        if status in (200, 201):
            ok += 1
            log(f"[上传] {index}/{len(files)} {relative}")
        else:
            log(f"[上传] 失败 {index}/{len(files)} {relative} -> {status} {body.get('error', '')[:160]}")
    log(f"[上传汇总] 变更 {ok - skipped} 个，跳过 {skipped} 个，共 {len(files)} 个")
    return ok == len(files)


def dispatch(token, owner, repo, branch="main", workflow=None):
    workflow = workflow or WORKFLOW
    url = f"{API}/repos/{owner}/{repo}/actions/workflows/{workflow}/dispatches"
    status, body, _ = request("POST", url, token, {"ref": branch})
    if status in (201, 204):
        log("[构建] 已触发 workflow")
        return True
    log(f"[构建] 触发失败 {status}: {body.get('error', '')[:200]}")
    return False


def latest_run_id(token, owner, repo):
    status, body, _ = request("GET", f"{API}/repos/{owner}/{repo}/actions/runs?per_page=1", token)
    if status == 200 and body.get("workflow_runs"):
        return body["workflow_runs"][0]["id"]
    return 0


def wait_run(token, owner, repo, baseline_id=0, timeout=2400, interval=20):
    """只认 dispatch 之后新建的 run，避开历史那条 cancelled。"""
    url = f"{API}/repos/{owner}/{repo}/actions/runs?event=workflow_dispatch&per_page=5"
    deadline = time.time() + timeout
    run_id = None
    while time.time() < deadline:
        status, body, _ = request("GET", url, token)
        if status == 200:
            for candidate in body.get("workflow_runs", []):
                if candidate["id"] <= baseline_id:
                    continue
                if run_id is None:
                    run_id = candidate["id"]
                    log(f"[构建] run #{candidate['run_number']} id={run_id} status={candidate['status']}")
                if candidate["id"] != run_id:
                    continue
                state = candidate.get("status")
                conclusion = candidate.get("conclusion")
                log(f"[构建] {state}/{conclusion}")
                if state == "completed":
                    return run_id if conclusion == "success" else None
        time.sleep(interval)
    log("[构建] 等待超时")
    return None


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D102
        return None


def fetch_artifact(url, token):
    """artifact 的 archive_download_url 会 302 到签名 S3 链接；
    签名链接带着 Authorization 头会 401，所以分两跳：先带 token 拿 Location，再裸取。"""
    opener = urllib.request.build_opener(_NoRedirect())
    signed = url
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}",
                                               "User-Agent": "peace-elite-ios-publisher",
                                               "Accept": "application/vnd.github+json"})
    try:
        with opener.open(req, timeout=90) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        if error.code in (301, 302, 303, 307, 308):
            signed = error.headers.get("Location", "")
        else:
            return error.code, error.read()
    if not signed:
        return 599, b"redirect without location"
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(signed, timeout=180) as response:
                return response.status, response.read()
        except Exception as error:  # noqa: BLE001
            log(f"[下载] 第 {attempt} 次失败：{type(error).__name__}: {error}")
            time.sleep(2 * attempt)
    return 599, b"download failed"


def download_artifacts(token, owner, repo, run_id, out_dir):
    out_dir.mkdir(parents=True, exist_ok=True)
    status, body, _ = request("GET", f"{API}/repos/{owner}/{repo}/actions/runs/{run_id}/artifacts", token)
    if status != 200:
        log(f"[下载] 列 artifacts 失败 {status}")
        return False
    artifacts = body.get("artifacts", [])
    if not artifacts:
        log("[下载] 该 run 没有 artifact")
        return False
    saved = []
    for artifact in artifacts:
        name = artifact["name"]
        target = out_dir / f"{name}.zip"
        status, blob = fetch_artifact(artifact["archive_download_url"], token)
        if status != 200:
            log(f"[下载] {name} 失败 {status}")
            continue
        target.write_bytes(blob)
        log(f"[下载] {name} -> {target} ({len(blob)} 字节)")
        saved.append(target)
    for archive in saved:
        extract_nested(archive, out_dir)
    return bool(saved)


def extract_nested(archive, out_dir):
    with zipfile.ZipFile(archive) as zipped:
        for member in zipped.namelist():
            if member.endswith("/"):
                continue
            data = zipped.read(member)
            target = out_dir / Path(member).name
            if Path(member).suffix == ".zip":
                inner = out_dir / ("inner-" + Path(member).name)
                inner.write_bytes(data)
                with zipfile.ZipFile(inner) as nested:
                    for sub in nested.namelist():
                        if sub.endswith("/"):
                            continue
                        (out_dir / Path(sub).name).write_bytes(nested.read(sub))
                log(f"[解压] 内层 {inner.name}")
            else:
                target.write_bytes(data)
                log(f"[解压] {target.name} ({len(data)} 字节)")


def main(argv=None):
    parser = argparse.ArgumentParser(description="把 ios-port 推到 GitHub 并跑 macOS runner")
    parser.add_argument("--repo", default="peace-elite-ios")
    parser.add_argument("--branch", default="main")
    parser.add_argument("--workflow", default=WORKFLOW, help="要触发的 workflow 文件名")
    parser.add_argument("--token", default=os.environ.get("GH_TOKEN", ""))
    parser.add_argument("--public", action="store_true", help="建公开仓库（Actions 免费额度更宽）")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--skip-push", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--out", default=str(ROOT / "build" / "ci"))
    args = parser.parse_args(argv)

    files = collect_files()
    total_bytes = sum((ROOT / name).stat().st_size for name in files)
    log(f"[清单] {len(files)} 个文件，共 {total_bytes} 字节")
    for name in files:
        log(f"  - {name}")
    if args.dry_run:
        log("[dry-run] 到此为止，未联网")
        return 0

    token = args.token.strip()
    if not token:
        log("缺少 token：先设置环境变量 GH_TOKEN，或给 --token")
        return 2

    status, me, _ = request("GET", f"{API}/user", token)
    if status != 200:
        log(f"token 校验失败 {status}: {me.get('error', '')[:200]}")
        return 2
    owner = me["login"]
    log(f"[账号] {owner}")

    if not args.skip_push:
        if not ensure_repo(token, owner, args.repo, private=not args.public):
            return 1
        if not upload_files(token, owner, args.repo, files, args.branch):
            return 1

    if args.skip_build:
        return 0

    baseline = latest_run_id(token, owner, args.repo)
    if not dispatch(token, owner, args.repo, args.branch, args.workflow):
        return 1
    run_id = wait_run(token, owner, args.repo, baseline)
    if not run_id:
        log("构建未成功，检查 Actions 日志")
        return 1
    if not download_artifacts(token, owner, args.repo, run_id, Path(args.out)):
        return 1
    log(f"产物已落到 {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
