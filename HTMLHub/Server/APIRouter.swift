import Foundation

protocol APIRouterBridge: AnyObject {
    func currentSettings() async -> ServerSettings
    func currentDeviceId() async -> String
    func currentServerBaseURL() async -> String
    func currentActiveProjectId() async -> String?
    func recentConsoleLogs(limit: Int) async -> [ConsoleLogEntry]
    func clearConsoleLogs() async
    func evaluateJSInActiveWebView(_ script: String) async throws -> String
    func notifyProjectsDidChange(projectId: String?, reason: String) async
    func requestOpenProject(id: String) async
    func requestReloadActiveWebView(reason: String) async
    func recordActivity(_ entry: AgentActivityEntry) async
}

final class APIRouter {
    private let store: ProjectStore
    private weak var bridge: APIRouterBridge?
    private weak var server: LANHTTPServer?
    private let decoder = JSONCoding.makeDecoder()

    init(store: ProjectStore, bridge: APIRouterBridge, server: LANHTTPServer) {
        self.store = store
        self.bridge = bridge
        self.server = server
    }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        if request.method == "OPTIONS" {
            return .noContent()
        }

        // Built-in LAN Web Studio UI
        if request.method == "GET" && (request.path == "/" || request.path == "/studio" || request.path == "/studio/") {
            return .html(WebStudioAssets.studioHTML)
        }

        // Static serving for HTML Apps & Readers: /apps/{projectId}/...
        if request.path == "/apps" || request.path == "/apps/" {
            return .redirect(to: "/")
        }
        if request.path.hasPrefix("/apps/") {
            return handleAppStaticRequest(request)
        }

        // REST API v1
        if request.path.hasPrefix("/api/v1/") || request.path == "/api/v1" {
            let response = await handleAPIRequest(request)
            if !request.isLocalhost && request.path != "/api/v1/health" {
                let entry = AgentActivityEntry(
                    method: request.method,
                    path: request.path,
                    statusCode: response.statusCode,
                    clientIP: request.clientIP,
                    summary: summarizeRequest(request, status: response.statusCode)
                )
                await bridge?.recordActivity(entry)
            }
            return response
        }

        return .error(status: 404, message: "Not found: \(request.path)")
    }

    // MARK: - Static App Serving

    private func handleAppStaticRequest(_ request: HTTPRequest) -> HTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else {
            return .error(status: 405, message: "Method not allowed")
        }

        let remainder = String(request.path.dropFirst("/apps/".count))
        guard !remainder.isEmpty else {
            return .error(status: 404, message: "Project ID missing")
        }

        // Redirect /apps/{id} -> /apps/{id}/ so relative paths resolve cleanly
        if !remainder.contains("/") {
            return .redirect(to: "/apps/\(remainder)/")
        }

        let slashIndex = remainder.firstIndex(of: "/")!
        let projectId = String(remainder[..<slashIndex])
        let rawSubpath = String(remainder[remainder.index(after: slashIndex)...])

        guard let project = store.getProject(id: projectId) else {
            return .html("<h1>404 - 未找到 HTML 项目: \(projectId)</h1>", status: 404)
        }

        let relativePath = rawSubpath.isEmpty ? project.entryFile : rawSubpath
        do {
            var fileData = try store.readFile(projectId: projectId, relativePath: relativePath)
            let mime = MIMEType.forPath(relativePath)

            // Optional desktop live-reload injection when previewed with ?live=1
            if request.queryItems["live"] == "1" && mime.hasPrefix("text/html"),
               var html = String(data: fileData, encoding: .utf8) {
                let liveSnippet = """
                <script>
                (function(){
                  try {
                    const es = new EventSource('/api/v1/events');
                    es.addEventListener('reload', function(ev) {
                      try {
                        const msg = JSON.parse(ev.data || '{}');
                        if (!msg.projectId || msg.projectId === '\(projectId)') { location.reload(); }
                      } catch(_) { location.reload(); }
                    });
                  } catch(_) {}
                })();
                </script>
                """
                if let range = html.range(of: "</body>", options: .caseInsensitive) {
                    html.replaceSubrange(range, with: liveSnippet + "</body>")
                } else {
                    html += liveSnippet
                }
                fileData = Data(html.utf8)
            }

            if request.method == "HEAD" {
                return .data(Data(), contentType: mime)
            }
            return .data(fileData, contentType: mime)
        } catch {
            return .error(status: 404, message: error.localizedDescription)
        }
    }

    // MARK: - API v1 Routing

    private func handleAPIRequest(_ request: HTTPRequest) async -> HTTPResponse {
        // Public health check
        if request.method == "GET" && request.path == "/api/v1/health" {
            let settings = await bridge?.currentSettings()
            return .jsonObject([
                "ok": true,
                "app": "HTMLHub",
                "version": "1.0.0",
                "requireAuth": settings?.requireAuth ?? false
            ])
        }

        let settings = await bridge?.currentSettings() ?? ServerSettings.defaultSettings(deviceName: "HTMLHub")

        // Auth validation for remote LAN clients
        if settings.requireAuth && !request.isLocalhost {
            guard let supplied = request.bearerToken, supplied == settings.apiToken else {
                return .error(status: 401, message: "未授权：请在 Header 中提供 Authorization: Bearer <token> 或 X-API-Key")
            }
        }

        // Write permission check
        let isWriteMethod = ["POST", "PUT", "PATCH", "DELETE"].contains(request.method)
        if isWriteMethod && !request.isLocalhost && !settings.allowRemoteEdit {
            return .error(status: 403, message: "iPhone 端已关闭局域网在线修改权限，请在 HTMLHub -> Agent 在线 中开启")
        }

        let subpath = String(request.path.dropFirst("/api/v1".count))

        // GET /api/v1/info
        if request.method == "GET" && subpath == "/info" {
            let deviceId = await bridge?.currentDeviceId() ?? ""
            let baseURL = await bridge?.currentServerBaseURL() ?? ""
            let activeId = await bridge?.currentActiveProjectId()
            let projects = store.listProjects()
            struct InfoResponse: Codable {
                let ok: Bool
                let app: String
                let apiVersion: String
                let deviceId: String
                let deviceName: String
                let baseURL: String
                let port: Int
                let activeProjectId: String?
                let projectCount: Int
                let allowRemoteEdit: Bool
                let allowRemoteJSEval: Bool
                let autoReloadOnChange: Bool
            }
            return .json(InfoResponse(
                ok: true,
                app: "HTMLHub",
                apiVersion: "v1",
                deviceId: deviceId,
                deviceName: settings.deviceName,
                baseURL: baseURL,
                port: Int(settings.port),
                activeProjectId: activeId,
                projectCount: projects.count,
                allowRemoteEdit: settings.allowRemoteEdit,
                allowRemoteJSEval: settings.allowRemoteJSEval,
                autoReloadOnChange: settings.autoReloadOnChange
            ))
        }

        // GET /api/v1/agent-guide
        if request.method == "GET" && subpath == "/agent-guide" {
            let baseURL = await bridge?.currentServerBaseURL() ?? "http://<iPhone-IP>:\(settings.port)"
            let guide = Self.buildAgentGuideMarkdown(baseURL: baseURL, settings: settings)
            return .text(guide, contentType: "text/markdown; charset=utf-8")
        }

        // GET /api/v1/sync/manifest
        if request.method == "GET" && subpath == "/sync/manifest" {
            let deviceId = await bridge?.currentDeviceId() ?? ""
            let manifest = store.buildManifest(deviceId: deviceId, deviceName: settings.deviceName)
            return .json(manifest)
        }

        // Runtime controls
        if subpath == "/runtime/reload" && request.method == "POST" {
            await bridge?.requestReloadActiveWebView(reason: "局域网 Agent 触发重载")
            broadcastReload(projectId: nil, reason: "manual-reload")
            return .jsonObject(["ok": true, "reloaded": true])
        }

        if subpath == "/runtime/console" {
            if request.method == "GET" {
                let limit = Int(request.queryItems["limit"] ?? "100") ?? 100
                let logs = await bridge?.recentConsoleLogs(limit: min(max(limit, 1), 500)) ?? []
                let activeId = await bridge?.currentActiveProjectId()
                struct ConsolePayload: Codable {
                    let ok: Bool
                    let activeProjectId: String?
                    let logs: [ConsoleLogEntry]
                }
                return .json(ConsolePayload(ok: true, activeProjectId: activeId, logs: logs))
            }
            if request.method == "DELETE" {
                await bridge?.clearConsoleLogs()
                return .jsonObject(["ok": true, "cleared": true])
            }
        }

        if subpath == "/runtime/eval" && request.method == "POST" {
            guard settings.allowRemoteJSEval || request.isLocalhost else {
                return .error(status: 403, message: "未开启远程 JS 调试 (allowRemoteJSEval)，请在 HTMLHub 设置中开启")
            }
            struct EvalBody: Decodable { let script: String }
            guard let payload = try? decoder.decode(EvalBody.self, from: request.body) else {
                return .error(status: 400, message: "请求体需为 JSON: {\"script\": \"...\"}")
            }
            do {
                let output = try await bridge?.evaluateJSInActiveWebView(payload.script) ?? ""
                return .jsonObject(["ok": true, "result": output])
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }
        }

        // Projects collection: /api/v1/projects
        if subpath == "/projects" || subpath == "/projects/" {
            if request.method == "GET" {
                struct ListResp: Codable { let ok: Bool; let projects: [HTMLProject] }
                return .json(ListResp(ok: true, projects: store.listProjects()))
            }
            if request.method == "POST" {
                return await handleCreateProject(request)
            }
            return .error(status: 405, message: "Method not allowed")
        }

        // Single project routes: /api/v1/projects/{id}...
        if subpath.hasPrefix("/projects/") {
            return await handleProjectSubroute(request, remainder: String(subpath.dropFirst("/projects/".count)))
        }

        return .error(status: 404, message: "Unknown API endpoint: \(request.path)")
    }

    // MARK: - Project Endpoints

    private func handleCreateProject(_ request: HTTPRequest) async -> HTTPResponse {
        let contentType = (request.header("content-type") ?? "").lowercased()
        let modeParam = ProjectMode(rawValue: request.queryItems["mode"] ?? request.header("x-project-mode") ?? "")

        do {
            // 1. Multipart form-data upload (HTML or ZIP)
            if contentType.contains("multipart/form-data") {
                let parts = MultipartParser.parse(body: request.body, contentType: request.header("content-type") ?? "")
                let nameField = parts.first(where: { $0.name == "name" }).flatMap { String(data: $0.data, encoding: .utf8) }
                let idField = parts.first(where: { $0.name == "id" }).flatMap { String(data: $0.data, encoding: .utf8) }
                let modeField = parts.first(where: { $0.name == "mode" })
                    .flatMap { String(data: $0.data, encoding: .utf8) }
                    .flatMap { ProjectMode(rawValue: $0) }
                let chosenMode = modeField ?? modeParam

                guard let filePart = parts.first(where: { $0.filename != nil }) ?? parts.first(where: { $0.name == "file" }) else {
                    return .error(status: 400, message: "multipart/form-data 中缺少文件字段 (file)")
                }
                let filename = filePart.filename ?? "upload.html"
                let project: HTMLProject
                if filename.lowercased().hasSuffix(".zip") || (filePart.contentType ?? "").contains("zip") {
                    let baseName = ((filename as NSString).deletingPathExtension)
                    project = try store.importZip(
                        data: filePart.data,
                        targetProjectId: idField,
                        defaultName: nameField?.isEmpty == false ? nameField! : baseName,
                        mode: chosenMode,
                        replaceExisting: request.queryItems["replace"] == "true"
                    )
                } else {
                    project = try store.importSingleHTML(data: filePart.data, filename: filename, mode: chosenMode)
                }
                await notifyChange(projectId: project.id, reason: "上传创建项目 \(project.name)")
                struct CreateResp: Codable { let ok: Bool; let project: HTMLProject }
                return .json(CreateResp(ok: true, project: project), status: 201)
            }

            // 2. Raw ZIP upload
            if contentType.contains("application/zip") || contentType.contains("application/x-zip") {
                let name = request.queryItems["name"] ?? "ZIP 上传项目"
                let id = request.queryItems["id"]
                let project = try store.importZip(
                    data: request.body,
                    targetProjectId: id,
                    defaultName: name,
                    mode: modeParam,
                    replaceExisting: request.queryItems["replace"] == "true"
                )
                await notifyChange(projectId: project.id, reason: "ZIP 上传项目 \(project.name)")
                struct CreateResp: Codable { let ok: Bool; let project: HTMLProject }
                return .json(CreateResp(ok: true, project: project), status: 201)
            }

            // 3. Raw HTML upload
            if contentType.contains("text/html") {
                let filename = request.queryItems["name"] ?? "uploaded.html"
                let project = try store.importSingleHTML(data: request.body, filename: filename, mode: modeParam)
                await notifyChange(projectId: project.id, reason: "HTML 上传项目 \(project.name)")
                struct CreateResp: Codable { let ok: Bool; let project: HTMLProject }
                return .json(CreateResp(ok: true, project: project), status: 201)
            }

            // 4. JSON create payload
            struct CreateProjectBody: Decodable {
                let id: String?
                let name: String
                let mode: ProjectMode?
                let description: String?
                let tags: [String]?
                let entryFile: String?
                let files: [String: String]?
            }

            let payload = try decoder.decode(CreateProjectBody.self, from: request.body)
            var fileMap: [String: Data] = [:]
            if let files = payload.files {
                for (path, content) in files {
                    fileMap[path] = Data(content.utf8)
                }
            }
            let project = try store.createProject(
                id: payload.id,
                name: payload.name,
                mode: payload.mode ?? modeParam ?? .app,
                description: payload.description ?? "",
                tags: payload.tags ?? [],
                entryFile: payload.entryFile ?? "index.html",
                initialFiles: fileMap
            )
            await notifyChange(projectId: project.id, reason: "创建项目 \(project.name)")
            struct CreateResp: Codable { let ok: Bool; let project: HTMLProject }
            return .json(CreateResp(ok: true, project: project), status: 201)
        } catch {
            return .error(status: 400, message: error.localizedDescription)
        }
    }

    private func handleProjectSubroute(_ request: HTTPRequest, remainder: String) async -> HTTPResponse {
        let components = remainder.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard let first = components.first, !first.isEmpty else {
            return .error(status: 400, message: "Missing project ID")
        }
        let projectId = String(first)

        // /api/v1/projects/{id}
        if components.count == 1 || (components.count == 2 && components[1].isEmpty) {
            return await handleSingleProject(request, projectId: projectId)
        }

        let action = String(components[1])
        let tail = components.count >= 3 ? String(components[2]) : ""

        switch action {
        case "files":
            if tail.isEmpty {
                guard request.method == "GET" else { return .error(status: 405, message: "Method not allowed") }
                do {
                    let files = try store.listFiles(projectId: projectId)
                    struct FilesResp: Codable { let ok: Bool; let projectId: String; let files: [ProjectFileNode] }
                    return .json(FilesResp(ok: true, projectId: projectId, files: files))
                } catch {
                    return .error(status: 404, message: error.localizedDescription)
                }
            } else {
                return await handleProjectFile(request, projectId: projectId, relativePath: tail)
            }

        case "batch":
            guard request.method == "POST" else { return .error(status: 405, message: "Method not allowed") }
            struct BatchReq: Decodable { let operations: [BatchFileOperation] }
            do {
                let req = try decoder.decode(BatchReq.self, from: request.body)
                let (project, count) = try store.applyBatch(projectId: projectId, operations: req.operations)
                await notifyChange(projectId: projectId, reason: "批量更新 \(count) 个文件")
                struct BatchResp: Codable { let ok: Bool; let applied: Int; let project: HTMLProject }
                return .json(BatchResp(ok: true, applied: count, project: project))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        case "upload-zip":
            guard request.method == "POST" else { return .error(status: 405, message: "Method not allowed") }
            do {
                let contentType = (request.header("content-type") ?? "").lowercased()
                let zipData: Data
                if contentType.contains("multipart/form-data") {
                    let parts = MultipartParser.parse(body: request.body, contentType: request.header("content-type") ?? "")
                    guard let filePart = parts.first(where: { $0.filename != nil }) ?? parts.first(where: { $0.name == "file" }) else {
                        return .error(status: 400, message: "缺少 ZIP 文件")
                    }
                    zipData = filePart.data
                } else {
                    zipData = request.body
                }
                let replace = request.queryItems["replace"] == "true" || request.header("x-replace") == "true"
                let existingName = store.getProject(id: projectId)?.name ?? projectId
                let project = try store.importZip(
                    data: zipData,
                    targetProjectId: projectId,
                    defaultName: existingName,
                    mode: nil,
                    replaceExisting: replace
                )
                await notifyChange(projectId: projectId, reason: "ZIP 覆盖上传")
                struct ZipResp: Codable { let ok: Bool; let project: HTMLProject }
                return .json(ZipResp(ok: true, project: project))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        case "export-zip":
            guard request.method == "GET" else { return .error(status: 405, message: "Method not allowed") }
            do {
                let zipData = try store.exportZip(projectId: projectId)
                return .data(
                    zipData,
                    contentType: "application/zip",
                    extraHeaders: ["Content-Disposition": "attachment; filename=\"\(projectId).zip\""]
                )
            } catch {
                return .error(status: 404, message: error.localizedDescription)
            }

        case "open":
            guard request.method == "POST" else { return .error(status: 405, message: "Method not allowed") }
            guard store.getProject(id: projectId) != nil else {
                return .error(status: 404, message: "未找到项目: \(projectId)")
            }
            await bridge?.requestOpenProject(id: projectId)
            return .jsonObject(["ok": true, "opened": projectId])

        case "reload":
            guard request.method == "POST" else { return .error(status: 405, message: "Method not allowed") }
            await bridge?.requestReloadActiveWebView(reason: "项目 \(projectId) 触发重载")
            broadcastReload(projectId: projectId, reason: "project-reload")
            return .jsonObject(["ok": true, "reloaded": projectId])

        default:
            return .error(status: 404, message: "Unknown project subroute: \(action)")
        }
    }

    private func handleSingleProject(_ request: HTTPRequest, projectId: String) async -> HTTPResponse {
        switch request.method {
        case "GET":
            guard let project = store.getProject(id: projectId) else {
                return .error(status: 404, message: "未找到项目: \(projectId)")
            }
            let files = (try? store.listFiles(projectId: projectId)) ?? []
            struct DetailResp: Codable { let ok: Bool; let project: HTMLProject; let files: [ProjectFileNode] }
            return .json(DetailResp(ok: true, project: project, files: files))

        case "PATCH":
            struct PatchMetaBody: Decodable {
                let name: String?
                let mode: ProjectMode?
                let description: String?
                let entryFile: String?
                let tags: [String]?
                let isFavorite: Bool?
            }
            do {
                let payload = try decoder.decode(PatchMetaBody.self, from: request.body)
                let updated = try store.updateProjectMetadata(
                    id: projectId,
                    name: payload.name,
                    mode: payload.mode,
                    description: payload.description,
                    entryFile: payload.entryFile,
                    tags: payload.tags,
                    isFavorite: payload.isFavorite
                )
                await notifyChange(projectId: projectId, reason: "更新项目信息")
                struct MetaResp: Codable { let ok: Bool; let project: HTMLProject }
                return .json(MetaResp(ok: true, project: updated))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        case "DELETE":
            do {
                try store.deleteProject(id: projectId)
                await notifyChange(projectId: projectId, reason: "删除项目 \(projectId)")
                return .jsonObject(["ok": true, "deleted": projectId])
            } catch {
                return .error(status: 404, message: error.localizedDescription)
            }

        default:
            return .error(status: 405, message: "Method not allowed")
        }
    }

    private func handleProjectFile(_ request: HTTPRequest, projectId: String, relativePath: String) async -> HTTPResponse {
        switch request.method {
        case "GET":
            do {
                let data = try store.readFile(projectId: projectId, relativePath: relativePath)
                let mime = MIMEType.forPath(relativePath)
                if request.queryItems["format"] == "json" {
                    let isText = MIMEType.isTextPath(relativePath)
                    if isText, let text = String(data: data, encoding: .utf8) {
                        return .jsonObject([
                            "ok": true,
                            "path": relativePath,
                            "size": data.count,
                            "mimeType": mime,
                            "encoding": "utf8",
                            "content": text
                        ])
                    } else {
                        return .jsonObject([
                            "ok": true,
                            "path": relativePath,
                            "size": data.count,
                            "mimeType": mime,
                            "encoding": "base64",
                            "content": data.base64EncodedString()
                        ])
                    }
                }
                return .data(data, contentType: mime)
            } catch {
                return .error(status: 404, message: error.localizedDescription)
            }

        case "PUT":
            do {
                let fileData: Data
                if request.queryItems["envelope"] == "json" {
                    struct Envelope: Decodable { let content: String; let encoding: String? }
                    let env = try decoder.decode(Envelope.self, from: request.body)
                    if env.encoding?.lowercased() == "base64" {
                        guard let decoded = Data(base64Encoded: env.content) else {
                            return .error(status: 400, message: "Base64 解码失败")
                        }
                        fileData = decoded
                    } else {
                        fileData = Data(env.content.utf8)
                    }
                } else {
                    fileData = request.body
                }

                let updated = try store.writeFile(projectId: projectId, relativePath: relativePath, data: fileData)
                await notifyChange(projectId: projectId, reason: "写入文件 \(relativePath)")
                struct WriteResp: Codable { let ok: Bool; let path: String; let bytes: Int; let project: HTMLProject }
                return .json(WriteResp(ok: true, path: relativePath, bytes: fileData.count, project: updated))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        case "PATCH":
            struct PatchBody: Decodable { let edits: [FilePatchEdit] }
            do {
                let body = try decoder.decode(PatchBody.self, from: request.body)
                let (updated, replacements) = try store.patchFile(projectId: projectId, relativePath: relativePath, edits: body.edits)
                await notifyChange(projectId: projectId, reason: "补丁修改 \(relativePath) (\(replacements)处)")
                struct PatchResp: Codable { let ok: Bool; let path: String; let replacements: Int; let project: HTMLProject }
                return .json(PatchResp(ok: true, path: relativePath, replacements: replacements, project: updated))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        case "DELETE":
            do {
                let updated = try store.deleteFile(projectId: projectId, relativePath: relativePath)
                await notifyChange(projectId: projectId, reason: "删除文件 \(relativePath)")
                struct DelResp: Codable { let ok: Bool; let deleted: String; let project: HTMLProject }
                return .json(DelResp(ok: true, deleted: relativePath, project: updated))
            } catch {
                return .error(status: 400, message: error.localizedDescription)
            }

        default:
            return .error(status: 405, message: "Method not allowed")
        }
    }

    // MARK: - Helpers

    private func notifyChange(projectId: String, reason: String) async {
        await bridge?.notifyProjectsDidChange(projectId: projectId, reason: reason)
        broadcastReload(projectId: projectId, reason: reason)
    }

    private func broadcastReload(projectId: String?, reason: String) {
        let escapedReason = reason.replacingOccurrences(of: "\"", with: "'")
        let pidPart = projectId.map { "\"\($0)\"" } ?? "null"
        server?.broadcastSSE(event: "reload", jsonPayload: "{\"projectId\":\(pidPart),\"reason\":\"\(escapedReason)\"}")
    }

    private func summarizeRequest(_ request: HTTPRequest, status: Int) -> String {
        if status >= 400 {
            return "失败 (\(status))"
        }
        switch request.method {
        case "GET": return "读取数据"
        case "POST": return "创建 / 执行操作"
        case "PUT": return "写入文件"
        case "PATCH": return "在线补丁修改"
        case "DELETE": return "删除资源"
        default: return request.method
        }
    }

    static func buildAgentGuideMarkdown(baseURL: String, settings: ServerSettings) -> String {
        let authHeader = settings.requireAuth
            ? "-H \"Authorization: Bearer \(settings.apiToken)\""
            : "# (当前未开启 Token 鉴权)"
        return """
        # HTMLHub LAN Agent API 指南

        你可以通过同局域网 HTTP API 直接管理、创建、在线修改并实时热重载 iPhone 上运行的 HTML 软件和 HTML 阅读内容。

        - **Base URL**: `\(baseURL)`
        - **认证 Header**: `Authorization: Bearer \(settings.apiToken)` (鉴权状态: \(settings.requireAuth ? "已开启" : "已关闭"))
        - **允许修改**: \(settings.allowRemoteEdit ? "是" : "否")
        - **修改后自动热重载**: \(settings.autoReloadOnChange ? "是" : "否")

        ## 常用操作

        1. **列出所有 HTML 项目**
        ```bash
        curl \(authHeader) "\(baseURL)/api/v1/projects"
        ```

        2. **新建项目并写入文件**
        ```bash
        curl -X POST \(authHeader) -H "Content-Type: application/json" \\
          "\(baseURL)/api/v1/projects" \\
          -d '{"name":"我的计算器","mode":"app","files":{"index.html":"<h1>Hello</h1>"}}'
        ```

        3. **读取项目文件**
        ```bash
        curl \(authHeader) "\(baseURL)/api/v1/projects/<PROJECT_ID>/files/index.html"
        ```

        4. **覆盖写入单个文件（自动触发手机端实时热重载）**
        ```bash
        curl -X PUT \(authHeader) --data-binary @index.html \\
          "\(baseURL)/api/v1/projects/<PROJECT_ID>/files/index.html"
        ```

        5. **精准局部补丁修改（推荐 Agent 使用，无需整文件重传）**
        ```bash
        curl -X PATCH \(authHeader) -H "Content-Type: application/json" \\
          "\(baseURL)/api/v1/projects/<PROJECT_ID>/files/index.html" \\
          -d '{"edits":[{"oldText":"旧代码","newText":"新代码","replaceAll":false}]}'
        ```

        6. **一次批量写入/删除多个文件**
        ```bash
        curl -X POST \(authHeader) -H "Content-Type: application/json" \\
          "\(baseURL)/api/v1/projects/<PROJECT_ID>/batch" \\
          -d '{"operations":[{"path":"index.html","action":"upsert","content":"..."},{"path":"app.js","action":"upsert","content":"..."}]}'
        ```

        7. **上传 ZIP 压缩包**
        ```bash
        curl -X POST \(authHeader) -F "file=@myapp.zip" "\(baseURL)/api/v1/projects/<PROJECT_ID>/upload-zip?replace=true"
        ```

        8. **远程在手机屏幕上打开项目 & 读取 WebView 控制台报错**
        ```bash
        curl -X POST \(authHeader) "\(baseURL)/api/v1/projects/<PROJECT_ID>/open"
        curl \(authHeader) "\(baseURL)/api/v1/runtime/console?limit=50"
        ```
        """
    }
}
