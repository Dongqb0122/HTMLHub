#!/usr/bin/env python3
"""
HTMLHub LAN MCP (Model Context Protocol) Server over stdio (JSON-RPC 2.0).
Zero third-party dependencies - runs with Python 3 standard library.

Configure in Claude Desktop / Claude Code / Cursor / Antigravity MCP config:
{
  "mcpServers": {
    "htmlhub-iphone": {
      "command": "python3",
      "args": ["/path/to/HTMLHub/tools/htmlhub_mcp.py"],
      "env": {
        "HTMLHUB_URL": "http://192.168.1.25:8765",
        "HTMLHUB_TOKEN": "YOUR_IPHONE_TOKEN"
      }
    }
  }
}
"""

from __future__ import annotations

import json
import os
import sys
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from htmlhub_cli import HTMLHubClient, push_directory  # noqa: E402


SERVER_INFO = {
    "name": "htmlhub-lan-mcp",
    "version": "1.0.0",
}

PROTOCOL_VERSION = "2024-11-05"


TOOLS: List[Dict[str, Any]] = [
    {
        "name": "htmlhub_info",
        "description": "获取局域网中 iPhone 上 HTMLHub 的设备状态、地址与当前打开的项目信息。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "htmlhub_list_projects",
        "description": "列出 iPhone 上所有 HTML 软件与 HTML 阅读项目。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "htmlhub_get_project",
        "description": "获取指定 HTML 项目的详细信息和完整文件树列表。",
        "inputSchema": {
            "type": "object",
            "properties": {"project_id": {"type": "string", "description": "项目 ID"}},
            "required": ["project_id"],
        },
    },
    {
        "name": "htmlhub_create_project",
        "description": "在 iPhone 上创建新的 HTML 软件或阅读项目，并可一次性写入多个初始文件。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string", "description": "项目名称"},
                "mode": {"type": "string", "enum": ["app", "reader"], "default": "app"},
                "project_id": {"type": "string", "description": "可选自定义项目 ID"},
                "description": {"type": "string", "description": "项目简介"},
                "entry_file": {"type": "string", "default": "index.html"},
                "files": {
                    "type": "object",
                    "description": "文件路径到文本内容的映射，如 {\"index.html\": \"<h1>Hi</h1>\"}",
                    "additionalProperties": {"type": "string"},
                },
            },
            "required": ["name"],
        },
    },
    {
        "name": "htmlhub_read_file",
        "description": "读取 iPhone 上指定 HTML 项目中的某个文件内容。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "path": {"type": "string", "description": "相对路径，例如 index.html 或 js/app.js"},
            },
            "required": ["project_id", "path"],
        },
    },
    {
        "name": "htmlhub_write_file",
        "description": "在 iPhone 项目中新建或覆盖写入单个文件，写入后会自动触发手机端实时热重载。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "path": {"type": "string"},
                "content": {"type": "string", "description": "UTF-8 文本文件内容"},
            },
            "required": ["project_id", "path", "content"],
        },
    },
    {
        "name": "htmlhub_patch_file",
        "description": "对 iPhone 上已有文件进行精准搜索替换修改（无需整文件重写），修改后自动热重载。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "path": {"type": "string"},
                "edits": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "oldText": {"type": "string"},
                            "newText": {"type": "string"},
                            "replaceAll": {"type": "boolean"},
                        },
                        "required": ["oldText", "newText"],
                    },
                },
            },
            "required": ["project_id", "path", "edits"],
        },
    },
    {
        "name": "htmlhub_batch_update",
        "description": "一次 HTTP 请求原子批量写入或删除多个项目文件并触发热重载。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "operations": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "path": {"type": "string"},
                            "action": {"type": "string", "enum": ["upsert", "delete"]},
                            "content": {"type": "string"},
                            "encoding": {"type": "string", "enum": ["utf8", "base64"]},
                        },
                        "required": ["path", "action"],
                    },
                },
            },
            "required": ["project_id", "operations"],
        },
    },
    {
        "name": "htmlhub_upload_directory",
        "description": "将本机电脑上的整个 HTML 目录增量上传到 iPhone 的指定项目（仅上传哈希变更的文件）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "local_dir": {"type": "string", "description": "电脑上的本地文件夹路径"},
                "delete_stale": {"type": "boolean", "default": False},
            },
            "required": ["project_id", "local_dir"],
        },
    },
    {
        "name": "htmlhub_open_project",
        "description": "远程命令 iPhone 屏幕立即打开并运行/阅读指定 HTML 项目。",
        "inputSchema": {
            "type": "object",
            "properties": {"project_id": {"type": "string"}},
            "required": ["project_id"],
        },
    },
    {
        "name": "htmlhub_reload",
        "description": "触发 iPhone 当前打开的 HTML 页面强制热重载。",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "htmlhub_get_console",
        "description": "读取 iPhone WebView 捕获的 console.log / warn / error 及运行时报错，用于在线调试。",
        "inputSchema": {
            "type": "object",
            "properties": {"limit": {"type": "integer", "default": 50}},
        },
    },
    {
        "name": "htmlhub_eval_js",
        "description": "在 iPhone 当前打开的 WebView 中执行 JavaScript 代码并返回结果（需在手机端开启权限）。",
        "inputSchema": {
            "type": "object",
            "properties": {"script": {"type": "string"}},
            "required": ["script"],
        },
    },
]


def make_client() -> HTMLHubClient:
    url = os.environ.get("HTMLHUB_URL", "http://127.0.0.1:8765")
    token = os.environ.get("HTMLHUB_TOKEN", "")
    return HTMLHubClient(url, token)


def execute_tool(name: str, args: Dict[str, Any]) -> Any:
    client = make_client()

    if name == "htmlhub_info":
        return client.info()
    if name == "htmlhub_list_projects":
        return {"projects": client.list_projects()}
    if name == "htmlhub_get_project":
        return client.get_project(args["project_id"])
    if name == "htmlhub_create_project":
        return client.create_project(
            name=args["name"],
            mode=args.get("mode", "app"),
            project_id=args.get("project_id"),
            description=args.get("description", ""),
            entry_file=args.get("entry_file", "index.html"),
            files=args.get("files"),
        )
    if name == "htmlhub_read_file":
        raw = client.read_file(args["project_id"], args["path"])
        return {"path": args["path"], "content": raw.decode("utf-8", errors="replace")}
    if name == "htmlhub_write_file":
        return client.write_file(args["project_id"], args["path"], args["content"].encode("utf-8"))
    if name == "htmlhub_patch_file":
        return client.patch_file(args["project_id"], args["path"], args["edits"])
    if name == "htmlhub_batch_update":
        pid = urllib.parse.quote(args["project_id"], safe="")
        return client.request_json("POST", f"/api/v1/projects/{pid}/batch", {"operations": args["operations"]})
    if name == "htmlhub_upload_directory":
        uploaded, deleted = push_directory(
            client,
            args["project_id"],
            Path(args["local_dir"]),
            delete_stale=bool(args.get("delete_stale", False)),
        )
        return {"ok": True, "uploaded": uploaded, "deleted": deleted}
    if name == "htmlhub_open_project":
        return client.open_project(args["project_id"])
    if name == "htmlhub_reload":
        return client.reload_runtime()
    if name == "htmlhub_get_console":
        return client.get_console(limit=int(args.get("limit", 50)))
    if name == "htmlhub_eval_js":
        return client.eval_js(args["script"])
    raise ValueError(f"Unknown tool: {name}")


def handle_rpc(request: Dict[str, Any]) -> Dict[str, Any] | None:
    req_id = request.get("id")
    method = request.get("method", "")
    params = request.get("params") or {}

    if method == "notifications/initialized":
        return None

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": SERVER_INFO,
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}

    if method == "tools/call":
        tool_name = params.get("name", "")
        tool_args = params.get("arguments") or {}
        try:
            result = execute_tool(tool_name, tool_args)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": json.dumps(result, ensure_ascii=False, indent=2)}],
                    "isError": False,
                },
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": f"Error: {exc}"}],
                    "isError": True,
                },
            }

    if req_id is None:
        return None
    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def self_test() -> int:
    init_resp = handle_rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
    assert init_resp and init_resp["result"]["serverInfo"]["name"] == "htmlhub-lan-mcp"
    list_resp = handle_rpc({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
    assert list_resp and len(list_resp["result"]["tools"]) == len(TOOLS)
    print(f"MCP self-test OK ({len(TOOLS)} tools registered).")
    return 0


def main() -> int:
    if "--self-test" in sys.argv:
        return self_test()

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        resp = handle_rpc(req)
        if resp is not None:
            sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
            sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
