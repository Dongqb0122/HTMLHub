import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject, APIRouterBridge {
    private static let settingsKey = "htmlhub.server.settings.v1"
    private static let deviceIdKey = "htmlhub.device.id.v1"
    private static let manualPeersKey = "htmlhub.manual.peers.v1"

    let store = ProjectStore()
    let server = LANHTTPServer()
    let discovery = BonjourDiscovery()
    let syncEngine = LANSyncEngine()
    let deviceId: String

    private var router: APIRouter?

    @Published var projects: [HTMLProject] = []
    @Published var settings: ServerSettings {
        didSet { persistSettings() }
    }
    @Published var isServerRunning: Bool = false
    @Published var serverError: String?
    @Published var localIP: String?
    @Published var activeProject: HTMLProject?
    @Published var reloadSignal: UUID = UUID()
    @Published var reloadBannerMessage: String?
    @Published var consoleLogs: [ConsoleLogEntry] = []
    @Published var agentActivities: [AgentActivityEntry] = []
    @Published var manualPeers: [LANPeer] = [] {
        didSet { persistManualPeers() }
    }
    @Published var toastMessage: String?

    var webViewEvaluator: ((String) async throws -> String)?

    init() {
        let defaults = UserDefaults.standard
        if let savedId = defaults.string(forKey: Self.deviceIdKey), !savedId.isEmpty {
            self.deviceId = savedId
        } else {
            let newId = String(UUID().uuidString.prefix(12)).lowercased()
            defaults.set(newId, forKey: Self.deviceIdKey)
            self.deviceId = newId
        }

        if let data = defaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONCoding.makeDecoder().decode(ServerSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = ServerSettings.defaultSettings(deviceName: UIDevice.current.name)
        }

        if let peersData = defaults.data(forKey: Self.manualPeersKey),
           let decodedPeers = try? JSONCoding.makeDecoder().decode([LANPeer].self, from: peersData) {
            self.manualPeers = decodedPeers
        }

        store.seedStarterProjectsIfNeeded()
        reloadProjectsFromDisk()
        refreshLocalIP()

        let apiRouter = APIRouter(store: store, bridge: self, server: server)
        self.router = apiRouter
        server.requestHandler = { request in
            await apiRouter.handle(request)
        }
        server.onStateChanged = { [weak self] running, _, errorMessage in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isServerRunning = running
                self.serverError = errorMessage
                self.refreshLocalIP()
                self.updateIdleTimer()
            }
        }

        if settings.autoStartServer {
            startServer()
        }
        discovery.start(ownDeviceId: deviceId)
    }

    // MARK: - Server Lifecycle

    var lanBaseURL: String {
        let ip = localIP ?? "127.0.0.1"
        return "http://\(ip):\(settings.port)"
    }

    var localAppLoopbackBaseURL: String {
        "http://127.0.0.1:\(settings.port)"
    }

    func startServer() {
        refreshLocalIP()
        server.start(
            port: settings.port,
            deviceId: deviceId,
            deviceName: settings.deviceName,
            projectCount: projects.count
        )
    }

    func stopServer() {
        server.stop()
    }

    func restartServer() {
        stopServer()
        startServer()
    }

    func refreshLocalIP() {
        localIP = NetworkUtils.localWiFiIPAddress()
    }

    func updateIdleTimer() {
        let keepAwake = (isServerRunning && settings.keepScreenAwakeWhenServing)
            || (activeProject?.readerPreferences.keepAwake == true)
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    func handleSceneDidBecomeActive() {
        refreshLocalIP()
        if settings.autoStartServer && !isServerRunning {
            startServer()
        }
        server.updateBonjourMetadata(
            deviceId: deviceId,
            deviceName: settings.deviceName,
            projectCount: projects.count
        )
        discovery.start(ownDeviceId: deviceId)
        updateIdleTimer()
    }

    // MARK: - Project Actions

    func reloadProjectsFromDisk() {
        let loaded = store.listProjects()
        self.projects = loaded
        if let active = activeProject, let updated = loaded.first(where: { $0.id == active.id }) {
            self.activeProject = updated
        }
        server.updateBonjourMetadata(
            deviceId: deviceId,
            deviceName: settings.deviceName,
            projectCount: loaded.count
        )
    }

    func openProject(_ project: HTMLProject) {
        if !isServerRunning {
            startServer()
        }
        store.markOpened(id: project.id)
        reloadProjectsFromDisk()
        activeProject = projects.first(where: { $0.id == project.id }) ?? project
        updateIdleTimer()
    }

    func closeActiveProject() {
        activeProject = nil
        webViewEvaluator = nil
        updateIdleTimer()
    }

    func toggleFavorite(_ project: HTMLProject) {
        _ = try? store.updateProjectMetadata(id: project.id, isFavorite: !project.isFavorite)
        reloadProjectsFromDisk()
    }

    func updateReaderPreferences(projectId: String, prefs: ReaderPreferences) {
        _ = try? store.updateProjectMetadata(id: projectId, readerPreferences: prefs)
        reloadProjectsFromDisk()
        updateIdleTimer()
    }

    func updateReadingProgress(projectId: String, progress: Double) {
        _ = try? store.updateProjectMetadata(id: projectId, readingProgress: progress)
        if let idx = projects.firstIndex(where: { $0.id == projectId }) {
            projects[idx].readingProgress = progress
        }
        if activeProject?.id == projectId {
            activeProject?.readingProgress = progress
        }
    }

    func deleteProject(_ project: HTMLProject) {
        if activeProject?.id == project.id {
            closeActiveProject()
        }
        try? store.deleteProject(id: project.id)
        reloadProjectsFromDisk()
    }

    func importIncomingFileURL(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            let filename = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            let imported: HTMLProject
            if ext == "zip" {
                let defaultName = url.deletingPathExtension().lastPathComponent
                imported = try store.importZip(data: data, defaultName: defaultName)
            } else {
                imported = try store.importSingleHTML(data: data, filename: filename)
            }
            reloadProjectsFromDisk()
            showToast("已导入: \(imported.name)")
        } catch {
            showToast("导入失败: \(error.localizedDescription)")
        }
    }

    func appendConsoleLog(projectId: String, level: String, message: String) {
        let entry = ConsoleLogEntry(projectId: projectId, level: level, message: message)
        consoleLogs.append(entry)
        if consoleLogs.count > 400 {
            consoleLogs.removeFirst(consoleLogs.count - 400)
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    func showReloadBanner(_ message: String) {
        reloadBannerMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if self.reloadBannerMessage == message {
                self.reloadBannerMessage = nil
            }
        }
    }

    func addManualPeer(name: String, host: String, port: Int) {
        let cleanHost = host
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanHost.isEmpty else { return }
        let peer = LANPeer(
            id: "manual-\(cleanHost):\(port)",
            name: name.isEmpty ? cleanHost : name,
            host: cleanHost,
            port: port,
            projectCount: 0,
            isManual: true,
            lastSeen: Date()
        )
        manualPeers.removeAll { $0.id == peer.id }
        manualPeers.insert(peer, at: 0)
    }

    func removeManualPeer(_ peer: LANPeer) {
        manualPeers.removeAll { $0.id == peer.id }
    }

    func buildAgentPromptForCopy() -> String {
        let projectSummary = projects.prefix(10).map { "- `\($0.id)` (\($0.name), \($0.mode.rawValue))" }.joined(separator: "\n")
        return """
        请通过局域网 HTTP API 直接操作我 iPhone 上运行的 HTMLHub（支持 HTML 软件和 HTML 阅读项目的在线创建、修改、补丁更新与实时热重载）：

        - Base URL: \(lanBaseURL)
        - 认证方式: \(settings.requireAuth ? "Header `Authorization: Bearer \(settings.apiToken)`" : "无鉴权")
        - 完整 API 说明接口: GET \(lanBaseURL)/api/v1/agent-guide

        常用接口：
        1. 查看项目列表: GET /api/v1/projects
        2. 查看项目文件: GET /api/v1/projects/{id}/files
        3. 读取文件内容: GET /api/v1/projects/{id}/files/{path}
        4. 写入/上传文件(自动热重载): PUT /api/v1/projects/{id}/files/{path}
        5. 精准局部修改(推荐): PATCH /api/v1/projects/{id}/files/{path} body: {"edits":[{"oldText":"...","newText":"..."}]}
        6. 批量修改多文件: POST /api/v1/projects/{id}/batch
        7. 在手机屏幕打开项目: POST /api/v1/projects/{id}/open
        8. 查看手机 WebView 控制台报错: GET /api/v1/runtime/console

        当前手机上的项目：
        \(projectSummary.isEmpty ? "(暂无)" : projectSummary)
        """
    }

    // MARK: - APIRouterBridge

    func currentSettings() async -> ServerSettings {
        settings
    }

    func currentDeviceId() async -> String {
        deviceId
    }

    func currentServerBaseURL() async -> String {
        lanBaseURL
    }

    func currentActiveProjectId() async -> String? {
        activeProject?.id
    }

    func recentConsoleLogs(limit: Int) async -> [ConsoleLogEntry] {
        Array(consoleLogs.suffix(limit))
    }

    func clearConsoleLogs() async {
        consoleLogs.removeAll()
    }

    func evaluateJSInActiveWebView(_ script: String) async throws -> String {
        guard let evaluator = webViewEvaluator else {
            throw ProjectStoreError.ioError("当前手机未打开任何 HTML 页面，请先调用 POST /api/v1/projects/{id}/open")
        }
        return try await evaluator(script)
    }

    func notifyProjectsDidChange(projectId: String?, reason: String) async {
        reloadProjectsFromDisk()
        if settings.autoReloadOnChange,
           let active = activeProject,
           projectId == nil || active.id == projectId {
            reloadSignal = UUID()
            showReloadBanner("已热重载 · \(reason)")
        }
    }

    func requestOpenProject(id: String) async {
        reloadProjectsFromDisk()
        if let target = projects.first(where: { $0.id == id }) {
            openProject(target)
        }
    }

    func requestReloadActiveWebView(reason: String) async {
        reloadSignal = UUID()
        showReloadBanner(reason)
    }

    func recordActivity(_ entry: AgentActivityEntry) async {
        agentActivities.insert(entry, at: 0)
        if agentActivities.count > 120 {
            agentActivities.removeLast(agentActivities.count - 120)
        }
    }

    // MARK: - Persistence

    private func persistSettings() {
        if let data = try? JSONCoding.makeEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private func persistManualPeers() {
        if let data = try? JSONCoding.makeEncoder().encode(manualPeers) {
            UserDefaults.standard.set(data, forKey: Self.manualPeersKey)
        }
    }
}
