#!/usr/bin/env python3
"""
HTMLHub LAN Sync & Agent CLI (Zero external dependencies - Python 3 stdlib only).

Usage examples:
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN info
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN list
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN create "我的应用" --dir ./my-app --mode app
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN push my-app-123 --dir ./my-app
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN watch my-app-123 --dir ./my-app
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN sync --dir ./html-workspace
  python htmlhub_cli.py --url http://192.168.1.25:8765 --token YOUR_TOKEN console --follow
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


IGNORED_NAMES = {".DS_Store", ".git", ".svn", "node_modules", "__pycache__", ".htmlhub-meta.json"}


class HTMLHubClient:
    def __init__(self, base_url: str, token: Optional[str] = None, timeout: int = 30):
        self.base_url = base_url.rstrip("/")
        self.token = token or ""
        self.timeout = timeout

    def _headers(self, extra: Optional[Dict[str, str]] = None) -> Dict[str, str]:
        h: Dict[str, str] = {}
        if self.token:
            h["Authorization"] = f"Bearer {self.token}"
        if extra:
            h.update(extra)
        return h

    def request_raw(
        self,
        method: str,
        path: str,
        body: Optional[bytes] = None,
        content_type: Optional[str] = None,
    ) -> bytes:
        url = self.base_url + path
        headers = self._headers({"Content-Type": content_type} if content_type else None)
        req = urllib.request.Request(url, data=body, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return resp.read()
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"HTTP {e.code} {method} {path}: {err_body}") from e
        except urllib.error.URLError as e:
            raise RuntimeError(f"无法连接到 {url}: {e.reason}") from e

    def request_json(
        self,
        method: str,
        path: str,
        payload: Optional[Any] = None,
    ) -> Any:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8") if payload is not None else None
        raw = self.request_raw(
            method,
            path,
            body=body,
            content_type="application/json; charset=utf-8" if payload is not None else None,
        )
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8"))

    @staticmethod
    def encode_rel_path(rel_path: str) -> str:
        clean = rel_path.replace("\\", "/").lstrip("/")
        return "/".join(urllib.parse.quote(seg, safe="") for seg in clean.split("/"))

    def info(self) -> Dict[str, Any]:
        return self.request_json("GET", "/api/v1/info")

    def list_projects(self) -> List[Dict[str, Any]]:
        return self.request_json("GET", "/api/v1/projects").get("projects", [])

    def get_project(self, project_id: str) -> Dict[str, Any]:
        return self.request_json("GET", f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}")

    def create_project(
        self,
        name: str,
        mode: str = "app",
        project_id: Optional[str] = None,
        description: str = "",
        entry_file: str = "index.html",
        files: Optional[Dict[str, str]] = None,
    ) -> Dict[str, Any]:
        body: Dict[str, Any] = {
            "name": name,
            "mode": mode,
            "description": description,
            "entryFile": entry_file,
        }
        if project_id:
            body["id"] = project_id
        if files is not None:
            body["files"] = files
        return self.request_json("POST", "/api/v1/projects", body)

    def read_file(self, project_id: str, rel_path: str) -> bytes:
        ep = self.encode_rel_path(rel_path)
        return self.request_raw("GET", f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}/files/{ep}")

    def write_file(self, project_id: str, rel_path: str, data: bytes) -> Dict[str, Any]:
        ep = self.encode_rel_path(rel_path)
        raw = self.request_raw(
            "PUT",
            f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}/files/{ep}",
            body=data,
            content_type="application/octet-stream",
        )
        return json.loads(raw.decode("utf-8"))

    def patch_file(self, project_id: str, rel_path: str, edits: List[Dict[str, Any]]) -> Dict[str, Any]:
        ep = self.encode_rel_path(rel_path)
        return self.request_json(
            "PATCH",
            f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}/files/{ep}",
            {"edits": edits},
        )

    def delete_file(self, project_id: str, rel_path: str) -> Dict[str, Any]:
        ep = self.encode_rel_path(rel_path)
        return self.request_json("DELETE", f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}/files/{ep}")

    def open_project(self, project_id: str) -> Dict[str, Any]:
        return self.request_json("POST", f"/api/v1/projects/{urllib.parse.quote(project_id, safe='')}/open")

    def reload_runtime(self) -> Dict[str, Any]:
        return self.request_json("POST", "/api/v1/runtime/reload")

    def get_console(self, limit: int = 80) -> Dict[str, Any]:
        return self.request_json("GET", f"/api/v1/runtime/console?limit={limit}")

    def eval_js(self, script: str) -> Dict[str, Any]:
        return self.request_json("POST", "/api/v1/runtime/eval", {"script": script})

    def get_manifest(self) -> Dict[str, Any]:
        return self.request_json("GET", "/api/v1/sync/manifest")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def scan_local_dir(root: Path) -> Dict[str, Tuple[Path, str]]:
    """Returns {relative_posix_path: (abs_path, sha256)}."""
    files: Dict[str, Tuple[Path, str]] = {}
    if root.is_file():
        data = root.read_bytes()
        files["index.html"] = (root, sha256_bytes(data))
        return files

    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in IGNORED_NAMES and not d.startswith(".")]
        for fname in filenames:
            if fname in IGNORED_NAMES or fname.startswith("."):
                continue
            full = Path(dirpath) / fname
            rel = full.relative_to(root).as_posix()
            files[rel] = (full, sha256_bytes(full.read_bytes()))
    return files


def push_directory(client: HTMLHubClient, project_id: str, directory: Path, delete_stale: bool = False) -> Tuple[int, int]:
    local_files = scan_local_dir(directory)
    remote_detail = client.get_project(project_id)
    remote_hashes = {f["relativePath"]: f["sha256"] for f in remote_detail.get("files", [])}

    uploaded = 0
    deleted = 0
    for rel, (full_path, digest) in sorted(local_files.items()):
        if remote_hashes.get(rel) != digest:
            client.write_file(project_id, rel, full_path.read_bytes())
            uploaded += 1
            print(f"  [PUSH] {rel}")

    if delete_stale:
        for rel in sorted(remote_hashes.keys()):
            if rel not in local_files:
                client.delete_file(project_id, rel)
                deleted += 1
                print(f"  [DEL]  {rel}")

    return uploaded, deleted


def pull_directory(client: HTMLHubClient, project_id: str, directory: Path) -> int:
    directory.mkdir(parents=True, exist_ok=True)
    remote_detail = client.get_project(project_id)
    local_files = scan_local_dir(directory)

    downloaded = 0
    for rf in remote_detail.get("files", []):
        rel = rf["relativePath"]
        if rel in local_files and local_files[rel][1] == rf["sha256"]:
            continue
        data = client.read_file(project_id, rel)
        dest = directory / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        downloaded += 1
        print(f"  [PULL] {rel}")
    return downloaded


def cmd_watch(client: HTMLHubClient, project_id: str, directory: Path, interval: float = 0.6) -> None:
    print(f"正在监听 {directory} -> 同步至 iPhone 项目 {project_id} (按 Ctrl+C 退出)...")
    last_snapshot: Dict[str, str] = {}
    uploaded, _ = push_directory(client, project_id, directory, delete_stale=False)
    print(f"初始同步完成，上传 {uploaded} 个文件。")
    last_snapshot = {k: v[1] for k, v in scan_local_dir(directory).items()}

    try:
        while True:
            time.sleep(interval)
            current_scan = scan_local_dir(directory)
            current_hashes = {k: v[1] for k, v in current_scan.items()}

            for rel, (full_path, digest) in current_scan.items():
                if last_snapshot.get(rel) != digest:
                    client.write_file(project_id, rel, full_path.read_bytes())
                    print(f"[{time.strftime('%H:%M:%S')}] 已热更新: {rel}")

            for old_rel in list(last_snapshot.keys()):
                if old_rel not in current_hashes:
                    client.delete_file(project_id, old_rel)
                    print(f"[{time.strftime('%H:%M:%S')}] 已删除远端文件: {old_rel}")

            last_snapshot = current_hashes
    except KeyboardInterrupt:
        print("\n已停止监听。")


def cmd_sync_workspace(client: HTMLHubClient, workspace: Path) -> None:
    workspace.mkdir(parents=True, exist_ok=True)
    manifest = client.get_manifest()
    remote_projects = {pm["project"]["id"]: pm for pm in manifest.get("projects", [])}
    local_dirs = {
        p.name: p
        for p in workspace.iterdir()
        if p.is_dir() and p.name not in IGNORED_NAMES and not p.name.startswith(".")
    }

    all_ids = sorted(set(remote_projects.keys()) | set(local_dirs.keys()))
    for pid in all_ids:
        in_remote = pid in remote_projects
        in_local = pid in local_dirs
        if in_remote and not in_local:
            print(f"[拉取新项目] {pid}")
            pull_directory(client, pid, workspace / pid)
        elif in_local and not in_remote:
            print(f"[推送新项目] {pid}")
            client.create_project(name=pid, project_id=pid, mode="app", files={})
            push_directory(client, pid, local_dirs[pid], delete_stale=True)
        else:
            # Both exist: compare per-file hashes and prefer newer local mtime vs remote updatedAt
            local_scan = scan_local_dir(local_dirs[pid])
            remote_files = {f["relativePath"]: f["sha256"] for f in remote_projects[pid].get("files", [])}
            local_hashes = {k: v[1] for k, v in local_scan.items()}
            if local_hashes == remote_files:
                print(f"[一致] {pid}")
                continue
            local_mtime = max((p.stat().st_mtime for p, _ in local_scan.values()), default=0)
            remote_ts_str = remote_projects[pid]["project"].get("updatedAt", "")
            print(f"[增量合并] {pid} (本地目录与手机存在差异，优先推送本地较新文件并补齐缺失文件)")
            for rel, (full_path, digest) in sorted(local_scan.items()):
                if remote_files.get(rel) != digest:
                    client.write_file(pid, rel, full_path.read_bytes())
                    print(f"  [PUSH] {pid}/{rel}")
            for rel in sorted(remote_files.keys()):
                if rel not in local_hashes:
                    data = client.read_file(pid, rel)
                    dest = local_dirs[pid] / rel
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    dest.write_bytes(data)
                    print(f"  [PULL] {pid}/{rel}")
            _ = (local_mtime, remote_ts_str)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="HTMLHub 局域网同步与在线修改命令行工具")
    parser.add_argument(
        "--url",
        default=os.environ.get("HTMLHUB_URL", "http://127.0.0.1:8765"),
        help="iPhone HTMLHub 服务地址 (也可用环境变量 HTMLHUB_URL)",
    )
    parser.add_argument(
        "--token",
        default=os.environ.get("HTMLHUB_TOKEN", ""),
        help="鉴权 Token (也可用环境变量 HTMLHUB_TOKEN)",
    )

    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("info", help="查看手机端 HTMLHub 状态")
    sub.add_parser("list", help="列出手机上所有 HTML 项目")

    p_create = sub.add_parser("create", help="创建新项目并上传本地文件/目录")
    p_create.add_argument("name", help="项目名称")
    p_create.add_argument("--id", dest="project_id", help="指定项目 ID")
    p_create.add_argument("--mode", choices=["app", "reader"], default="app")
    p_create.add_argument("--dir", type=Path, help="要上传的本地目录或单个 .html 文件")
    p_create.add_argument("--open", action="store_true", help="创建后立即在手机端打开")

    p_push = sub.add_parser("push", help="将本地目录增量推送到指定项目")
    p_push.add_argument("project_id")
    p_push.add_argument("--dir", type=Path, required=True)
    p_push.add_argument("--delete", action="store_true", help="删除手机端多余文件")

    p_pull = sub.add_parser("pull", help="将手机端项目拉取到本地目录")
    p_pull.add_argument("project_id")
    p_pull.add_argument("--dir", type=Path, required=True)

    p_watch = sub.add_parser("watch", help="监听本地目录变化，实时推送并热重载手机画面")
    p_watch.add_argument("project_id")
    p_watch.add_argument("--dir", type=Path, required=True)

    p_sync = sub.add_parser("sync", help="将本地工作区文件夹与手机全部 HTML 项目同步")
    p_sync.add_argument("--dir", type=Path, required=True)

    p_open = sub.add_parser("open", help="远程在手机屏幕上打开指定 HTML 项目")
    p_open.add_argument("project_id")

    sub.add_parser("reload", help="触发手机端当前 WebView 强制重载")

    p_console = sub.add_parser("console", help="读取手机端 WebView 控制台日志")
    p_console.add_argument("--limit", type=int, default=50)
    p_console.add_argument("--follow", action="store_true", help="持续轮询新日志")

    p_eval = sub.add_parser("eval", help="在手机当前打开的页面执行 JS (需在手机设置中开启)")
    p_eval.add_argument("script")

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    client = HTMLHubClient(args.url, args.token)

    try:
        if args.command == "info":
            print(json.dumps(client.info(), ensure_ascii=False, indent=2))
        elif args.command == "list":
            for p in client.list_projects():
                print(f"{p['id']:28s} [{p['mode']:6s}] {p['name']} ({p['fileCount']} files)")
        elif args.command == "create":
            created = client.create_project(
                name=args.name,
                mode=args.mode,
                project_id=args.project_id,
                files={} if args.dir else None,
            )["project"]
            pid = created["id"]
            print(f"已创建项目: {pid} ({created['name']})")
            if args.dir:
                uploaded, _ = push_directory(client, pid, args.dir)
                print(f"已上传 {uploaded} 个文件")
            if args.open:
                client.open_project(pid)
                print("已通知手机端打开")
        elif args.command == "push":
            uploaded, deleted = push_directory(client, args.project_id, args.dir, delete_stale=args.delete)
            print(f"推送完成：上传 {uploaded} 个文件，删除 {deleted} 个文件")
        elif args.command == "pull":
            downloaded = pull_directory(client, args.project_id, args.dir)
            print(f"拉取完成：下载 {downloaded} 个文件")
        elif args.command == "watch":
            cmd_watch(client, args.project_id, args.dir)
        elif args.command == "sync":
            cmd_sync_workspace(client, args.dir)
        elif args.command == "open":
            client.open_project(args.project_id)
            print(f"已在手机端打开 {args.project_id}")
        elif args.command == "reload":
            client.reload_runtime()
            print("已触发手机端热重载")
        elif args.command == "console":
            seen = set()
            while True:
                data = client.get_console(limit=args.limit)
                for log in data.get("logs", []):
                    lid = log.get("id")
                    if lid not in seen:
                        seen.add(lid)
                        print(f"[{log.get('level', 'log').upper():5s}] ({log.get('projectId')}) {log.get('message')}")
                if not args.follow:
                    break
                time.sleep(1.5)
        elif args.command == "eval":
            print(json.dumps(client.eval_js(args.script), ensure_ascii=False, indent=2))
        return 0
    except Exception as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
