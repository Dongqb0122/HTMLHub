# HTMLHub — iOS 本地 HTML 软件运行器、阅读器 & 局域网 Agent 协作终端

HTMLHub 是一款纯原生 Swift / SwiftUI 开发的 iOS 应用（零第三方依赖），专为在 iPhone / iPad 上运行离线 **HTML5 软件**、阅读 **HTML 内容**、执行 **同局域网增量同步** 以及让 **局域网 AI Agent 在线修改上传与热重载** 而设计，并内置 **GitHub Actions 自动编译 `.ipa`** 流水线。

---

## 核心特性

### 1. HTML 软件 & HTML 阅读双模式
- **HTML 软件模式**：通过内置本地 HTTP 服务器运行（`http://127.0.0.1:<port>/apps/<id>/`），完整支持 ES Module、Fetch、LocalStorage、IndexedDB、Canvas、WebAudio、`alert/confirm/prompt`；全屏沉浸体验，配备可折叠悬浮胶囊按钮与 WebView JS 控制台查看器。
- **HTML 阅读模式**：支持字号缩放（75%–200%）、行距调节、四种外观主题（原始样式 / 纯净白 / 护眼纸 / 深色夜读）、自动提取 H1–H4 目录大纲、页内搜索及阅读进度自动记忆。
- **多种导入方式**：支持从系统「文件」App 导入 `.html` / `.zip`、其他 App 分享打开、直接粘贴 HTML 源码、新建模板，以及通过系统「文件 -> 我的 iPhone -> HTMLHub -> Projects」直接拷贝多文件项目。

### 2. 同局域网同步（Bonjour 自动发现 + 增量差异比对）
- 通过 Apple `Network.framework` 广播与发现 `_htmlhub._tcp` Bonjour 服务，同一 Wi-Fi 下的多台 iOS 设备自动互相发现。
- 也支持手动输入局域网 IP:端口连接节点。
- 基于每个文件的 **SHA-256 哈希** 与更新时间进行差异预览，支持 **一键双向同步 / 全部推送 / 全部拉取**，仅传输变更文件。

### 3. 同局域网 Agent 在线修改、上传与实时热重载
- 内置局域网 HTTP/1.1 + SSE 服务与鉴权 Token（支持 `Authorization: Bearer <token>` 或 `X-API-Key`）。
- **App 内一键复制 AI Agent 接入提示词**：粘贴给 Claude Code、Cursor、Codex、Antigravity 等 Agent 即可在线读取、打补丁、上传并调试手机里的 HTML 应用。
- **精准补丁接口 (`PATCH /files/{path}`)** 与 **原子批量接口 (`POST /batch`)**：每次修改自动触发 iPhone 端 WebView **即时热重载**。
- **远程调试闭环**：Agent 可调用 `POST /open` 远程在手机屏幕打开项目，通过 `GET /runtime/console` 拉取手机端 JS 报错，按需开启 `POST /runtime/eval` 远程执行 JS。
- **内置局域网 Web 工作台**：电脑浏览器访问 `http://<iPhone-IP>:8765/` 即可拖拽上传 HTML/ZIP、在线编辑代码（`Ctrl+S` 立即热重载手机）、桌面实时预览与查看手机日志。
- **配套零依赖工具 (`tools/`)**：
  - `tools/htmlhub_cli.py`：本地文件夹同步、增量推送/拉取、`watch` 保存即热更新。
  - `tools/htmlhub_mcp.py`：标准 MCP (Model Context Protocol) 桥接服务，零依赖直接接入支持 MCP 的 AI Agent。

---

## 使用 GitHub Actions 编译 `.ipa` 文件

本项目使用 **XcodeGen (`project.yml`)** 自动生成 Xcode 工程，零外部依赖，推送到 GitHub 后可自动在云端 macOS Runner 上编译出真机 `arm64` `.ipa` 文件。

### 方式 A：免证书编译 Unsigned IPA（推荐，零配置）
适用于 **TrollStore（巨魔）、AltStore、SideStore、Sideloadly、ESign、Feather、LiveContainer** 等安装方式：

1. 在 GitHub 上新建一个仓库（公开或私有均可），将本项目所有文件推送上去：
   ```bash
   git init
   git add .
   git commit -m "Initial commit: HTMLHub iOS app"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/HTMLHub.git
   git push -u origin main
   ```
2. 打开 GitHub 仓库的 **Actions** 页面，等待 `Build iOS IPA` 工作流自动运行完成（也可点击右侧 **Run workflow** 手动触发，并可勾选 `create_release` 自动发布到 Releases）。
3. 构建完成后，在工作流页面的 **Artifacts** 区域下载 `HTMLHub-1.0.0-unsigned-ipa`，解压即可获得 `HTMLHub-1.0.0-unsigned.ipa`。
4. 如需自动打 Tag 并发布到 GitHub Releases：
   ```bash
   git tag v1.0.0
   git push origin v1.0.0
   ```

### 方式 B：使用个人/企业签名证书编译 Signed IPA（可选）
在 GitHub 仓库 `Settings -> Secrets and variables -> Actions` 添加以下 Secrets 后，在手动触发 `Build iOS IPA` 时选择 `sign_mode = signed`：
- `BUILD_CERTIFICATE_BASE64`：`.p12` 证书文件的 Base64 编码
- `P12_PASSWORD`：`.p12` 证书密码
- `BUILD_PROVISION_PROFILE_BASE64`：`.mobileprovision` 描述文件的 Base64 编码
- `EXPORT_OPTIONS_PLIST_BASE64`：`ExportOptions.plist` 的 Base64 编码
- `KEYCHAIN_PASSWORD`（可选）：临时钥匙串密码

---

## 局域网 Agent 与同步工具使用

### 1. 直接给 AI Agent 使用（最简单）
1. 在 iPhone 打开 **HTMLHub -> Agent 在线**，确认服务运行中。
2. 点击 **「一键复制 AI Agent 接入指令」**，发送给你的 AI Coding Agent（Claude Code / Cursor / Codex / Antigravity 等）。
3. Agent 即可通过局域网 HTTP API 直接创建、修改、补丁更新你的 HTML 软件，并在手机上实时热重载。

### 2. 使用 MCP Server 接入 AI Agent
在 Claude Code / Cursor / Claude Desktop / Antigravity 的 MCP 配置中加入：

```json
{
  "mcpServers": {
    "htmlhub-iphone": {
      "command": "python3",
      "args": ["/你的路径/HTMLHub/tools/htmlhub_mcp.py"],
      "env": {
        "HTMLHUB_URL": "http://192.168.1.25:8765",
        "HTMLHUB_TOKEN": "手机上显示的Token"
      }
    }
  }
}
```

### 3. 使用 Python CLI 同步与实时热重载
```bash
# 查看手机上的 HTML 项目
python3 tools/htmlhub_cli.py --url http://192.168.1.25:8765 --token <TOKEN> list

# 创建新项目并上传本地目录，同时在手机端自动打开
python3 tools/htmlhub_cli.py --url http://192.168.1.25:8765 --token <TOKEN> create "计算器" --dir ./calc --mode app --open

# 监听本地文件夹变化，保存即自动上传并热重载手机画面
python3 tools/htmlhub_cli.py --url http://192.168.1.25:8765 --token <TOKEN> watch <PROJECT_ID> --dir ./calc

# 将整个本地工作区与手机所有项目双向增量同步
python3 tools/htmlhub_cli.py --url http://192.168.1.25:8765 --token <TOKEN> sync --dir ./my-html-workspace

# 实时追踪手机 WebView 的 console.log 与报错
python3 tools/htmlhub_cli.py --url http://192.168.1.25:8765 --token <TOKEN> console --follow
```

---

## REST API v1 速查表

所有 `/api/v1/*` 接口（`/health` 除外）在开启鉴权时需携带 `Authorization: Bearer <TOKEN>` 或 `X-API-Key: <TOKEN>`：

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| `GET` | `/api/v1/health` | 健康检查 |
| `GET` | `/api/v1/info` | 设备信息、服务状态、当前打开项目 |
| `GET` | `/api/v1/agent-guide` | 返回实时配置好的 Markdown Agent 指南 |
| `GET` | `/api/v1/projects` | 获取所有项目列表 |
| `POST` | `/api/v1/projects` | 创建项目（支持 JSON / 原始 HTML / 原始 ZIP / multipart） |
| `GET` | `/api/v1/projects/{id}` | 获取项目详情与文件树 |
| `PATCH` | `/api/v1/projects/{id}` | 更新名称、模式(`app`/`reader`)、入口文件、标签 |
| `DELETE` | `/api/v1/projects/{id}` | 删除项目 |
| `GET` | `/api/v1/projects/{id}/files` | 列出项目内全部文件及 SHA-256 |
| `GET` | `/api/v1/projects/{id}/files/{path}` | 读取文件内容（`?format=json` 返回 JSON 包装） |
| `PUT` | `/api/v1/projects/{id}/files/{path}` | 写入/覆盖文件并触发热重载 |
| `PATCH` | `/api/v1/projects/{id}/files/{path}` | 搜索替换补丁修改（`{"edits":[{"oldText":"...","newText":"..."}]}`） |
| `DELETE` | `/api/v1/projects/{id}/files/{path}` | 删除文件 |
| `POST` | `/api/v1/projects/{id}/batch` | 批量写入/删除多个文件 |
| `POST` | `/api/v1/projects/{id}/upload-zip` | 上传 ZIP 并解压到项目（`?replace=true` 可清空覆盖） |
| `GET` | `/api/v1/projects/{id}/export-zip` | 导出整个项目为 ZIP |
| `POST` | `/api/v1/projects/{id}/open` | 远程在手机屏幕打开项目 |
| `POST` | `/api/v1/runtime/reload` | 触发手机端 WebView 强制重载 |
| `GET` | `/api/v1/runtime/console` | 读取手机端 WebView 控制台日志与异常 |
| `POST` | `/api/v1/runtime/eval` | 在手机当前页面执行 JS（需在手机设置中开启） |
| `GET` | `/api/v1/sync/manifest` | 获取全量项目与文件 SHA-256 同步清单 |
| `GET` | `/api/v1/events` | SSE 实时热重载事件流 |
