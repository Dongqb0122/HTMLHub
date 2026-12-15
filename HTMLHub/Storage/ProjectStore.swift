import Foundation
import CryptoKit

enum ProjectStoreError: LocalizedError {
    case projectNotFound(String)
    case fileNotFound(String)
    case invalidPath(String)
    case invalidProjectId(String)
    case patchTargetNotFound(String)
    case encodingError(String)
    case ioError(String)

    var errorDescription: String? {
        switch self {
        case .projectNotFound(let id): return "未找到项目: \(id)"
        case .fileNotFound(let path): return "未找到文件: \(path)"
        case .invalidPath(let path): return "非法文件路径: \(path)"
        case .invalidProjectId(let id): return "非法项目 ID: \(id)"
        case .patchTargetNotFound(let snippet): return "补丁替换失败，未找到目标文本: \(snippet.prefix(60))"
        case .encodingError(let msg): return "编码错误: \(msg)"
        case .ioError(let msg): return "读写错误: \(msg)"
        }
    }
}

final class ProjectStore {
    static let metadataFilename = ".htmlhub-meta.json"

    private let fileManager = FileManager.default
    private let queue = DispatchQueue(label: "com.htmlhub.projectstore")
    private let encoder = JSONCoding.makeEncoder(pretty: true)
    private let decoder = JSONCoding.makeDecoder()

    let projectsRootURL: URL

    init() {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.projectsRootURL = docs.appendingPathComponent("Projects", isDirectory: true)
        try? fileManager.createDirectory(at: projectsRootURL, withIntermediateDirectories: true)
    }

    // MARK: - Public API

    func listProjects() -> [HTMLProject] {
        queue.sync {
            unsafeListProjects()
        }
    }

    func getProject(id: String) -> HTMLProject? {
        queue.sync {
            guard isValidProjectId(id) else { return nil }
            return unsafeLoadProject(id: id)
        }
    }

    func projectDirectoryURL(id: String) -> URL {
        projectsRootURL.appendingPathComponent(id, isDirectory: true)
    }

    func listFiles(projectId: String) throws -> [ProjectFileNode] {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }
            return try unsafeListFiles(projectId: projectId)
        }
    }

    func readFile(projectId: String, relativePath: String) throws -> Data {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            let cleanPath = try sanitizeRelativePath(relativePath)
            let url = projectDirectoryURL(id: projectId).appendingPathComponent(cleanPath)
            guard fileManager.fileExists(atPath: url.path) else {
                throw ProjectStoreError.fileNotFound(cleanPath)
            }
            return try Data(contentsOf: url)
        }
    }

    func writeFile(projectId: String, relativePath: String, data: Data) throws -> HTMLProject {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }
            let cleanPath = try sanitizeRelativePath(relativePath)
            try unsafeWriteFile(projectId: projectId, cleanPath: cleanPath, data: data)
            return try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: true)
        }
    }

    func patchFile(projectId: String, relativePath: String, edits: [FilePatchEdit]) throws -> (HTMLProject, Int) {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }
            let cleanPath = try sanitizeRelativePath(relativePath)
            let url = projectDirectoryURL(id: projectId).appendingPathComponent(cleanPath)
            guard fileManager.fileExists(atPath: url.path) else {
                throw ProjectStoreError.fileNotFound(cleanPath)
            }
            let rawData = try Data(contentsOf: url)
            guard var text = String(data: rawData, encoding: .utf8) else {
                throw ProjectStoreError.encodingError("目标文件不是 UTF-8 文本，无法执行文本补丁: \(cleanPath)")
            }

            var totalReplacements = 0
            for edit in edits {
                guard !edit.oldText.isEmpty else {
                    throw ProjectStoreError.patchTargetNotFound("(空字符串)")
                }
                if edit.replaceAll == true {
                    let occurrences = text.components(separatedBy: edit.oldText).count - 1
                    guard occurrences > 0 else {
                        throw ProjectStoreError.patchTargetNotFound(edit.oldText)
                    }
                    text = text.replacingOccurrences(of: edit.oldText, with: edit.newText)
                    totalReplacements += occurrences
                } else {
                    guard let range = text.range(of: edit.oldText) else {
                        throw ProjectStoreError.patchTargetNotFound(edit.oldText)
                    }
                    text.replaceSubrange(range, with: edit.newText)
                    totalReplacements += 1
                }
            }

            try unsafeWriteFile(projectId: projectId, cleanPath: cleanPath, data: Data(text.utf8))
            let updated = try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: true)
            return (updated, totalReplacements)
        }
    }

    func deleteFile(projectId: String, relativePath: String) throws -> HTMLProject {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }
            let cleanPath = try sanitizeRelativePath(relativePath)
            let url = projectDirectoryURL(id: projectId).appendingPathComponent(cleanPath)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
            return try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: true)
        }
    }

    func applyBatch(projectId: String, operations: [BatchFileOperation]) throws -> (HTMLProject, Int) {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }

            var applied = 0
            for op in operations {
                let cleanPath = try sanitizeRelativePath(op.path)
                switch op.action.lowercased() {
                case "delete":
                    let url = projectDirectoryURL(id: projectId).appendingPathComponent(cleanPath)
                    if fileManager.fileExists(atPath: url.path) {
                        try fileManager.removeItem(at: url)
                        applied += 1
                    }
                case "upsert", "write", "put":
                    let contentStr = op.content ?? ""
                    let fileData: Data
                    if op.encoding?.lowercased() == "base64" {
                        guard let decoded = Data(base64Encoded: contentStr) else {
                            throw ProjectStoreError.encodingError("Base64 解码失败: \(cleanPath)")
                        }
                        fileData = decoded
                    } else {
                        fileData = Data(contentStr.utf8)
                    }
                    try unsafeWriteFile(projectId: projectId, cleanPath: cleanPath, data: fileData)
                    applied += 1
                default:
                    throw ProjectStoreError.ioError("不支持的批量操作类型: \(op.action)")
                }
            }

            let updated = try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: true)
            return (updated, applied)
        }
    }

    func createProject(
        id requestedId: String? = nil,
        name: String,
        mode: ProjectMode = .app,
        description: String = "",
        tags: [String] = [],
        entryFile: String = "index.html",
        initialFiles: [String: Data] = [:]
    ) throws -> HTMLProject {
        try queue.sync {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = trimmedName.isEmpty ? "未命名 HTML 项目" : trimmedName
            let projectId: String
            if let req = requestedId?.trimmingCharacters(in: .whitespacesAndNewlines), !req.isEmpty {
                let sanitized = sanitizeProjectId(req)
                guard !sanitized.isEmpty else { throw ProjectStoreError.invalidProjectId(req) }
                projectId = sanitized
            } else {
                projectId = generateUniqueProjectId(from: finalName)
            }

            let dir = projectDirectoryURL(id: projectId)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

            let cleanEntry = (try? sanitizeRelativePath(entryFile)) ?? "index.html"
            let now = Date()
            let project = HTMLProject(
                id: projectId,
                name: finalName,
                description: description,
                mode: mode,
                entryFile: cleanEntry,
                tags: tags,
                isFavorite: false,
                createdAt: now,
                updatedAt: now
            )
            try unsafeSaveMetadata(project)

            if initialFiles.isEmpty {
                let starter = mode == .reader
                    ? Self.makeBlankReaderHTML(title: finalName)
                    : Self.makeBlankAppHTML(title: finalName)
                try unsafeWriteFile(projectId: projectId, cleanPath: cleanEntry, data: Data(starter.utf8))
            } else {
                for (path, data) in initialFiles {
                    let cleanPath = try sanitizeRelativePath(path)
                    try unsafeWriteFile(projectId: projectId, cleanPath: cleanPath, data: data)
                }
            }

            return try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: false)
        }
    }

    func upsertProjectFromSync(project: HTMLProject) throws -> HTMLProject {
        try queue.sync {
            guard isValidProjectId(project.id) else {
                throw ProjectStoreError.invalidProjectId(project.id)
            }
            let dir = projectDirectoryURL(id: project.id)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            try unsafeSaveMetadata(project)
            return project
        }
    }

    func updateProjectMetadata(
        id: String,
        name: String? = nil,
        mode: ProjectMode? = nil,
        description: String? = nil,
        entryFile: String? = nil,
        tags: [String]? = nil,
        isFavorite: Bool? = nil,
        readingProgress: Double? = nil,
        readerPreferences: ReaderPreferences? = nil,
        updatedAtOverride: Date? = nil
    ) throws -> HTMLProject {
        try queue.sync {
            guard isValidProjectId(id) else { throw ProjectStoreError.invalidProjectId(id) }
            guard var project = unsafeLoadProject(id: id) else {
                throw ProjectStoreError.projectNotFound(id)
            }

            var contentMetaChanged = false
            if let name = name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                project.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                contentMetaChanged = true
            }
            if let mode = mode {
                project.mode = mode
                contentMetaChanged = true
            }
            if let description = description {
                project.description = description
                contentMetaChanged = true
            }
            if let entryFile = entryFile, let clean = try? sanitizeRelativePath(entryFile) {
                project.entryFile = clean
                contentMetaChanged = true
            }
            if let tags = tags {
                project.tags = tags
                contentMetaChanged = true
            }
            if let isFavorite = isFavorite {
                project.isFavorite = isFavorite
            }
            if let readingProgress = readingProgress {
                project.readingProgress = min(max(readingProgress, 0), 1)
            }
            if let readerPreferences = readerPreferences {
                project.readerPreferences = readerPreferences
            }

            if let overrideDate = updatedAtOverride {
                project.updatedAt = overrideDate
            } else if contentMetaChanged {
                project.updatedAt = Date()
            }

            try unsafeSaveMetadata(project)
            return project
        }
    }

    func markOpened(id: String) {
        queue.sync {
            guard var project = unsafeLoadProject(id: id) else { return }
            project.lastOpenedAt = Date()
            try? unsafeSaveMetadata(project)
        }
    }

    func deleteProject(id: String) throws {
        try queue.sync {
            guard isValidProjectId(id) else { throw ProjectStoreError.invalidProjectId(id) }
            let dir = projectDirectoryURL(id: id)
            guard fileManager.fileExists(atPath: dir.path) else {
                throw ProjectStoreError.projectNotFound(id)
            }
            try fileManager.removeItem(at: dir)
        }
    }

    func importZip(
        data: Data,
        targetProjectId: String? = nil,
        defaultName: String,
        mode: ProjectMode? = nil,
        replaceExisting: Bool = false
    ) throws -> HTMLProject {
        let rawEntries = try ZipArchive.extract(data: data)
        let entries = ZipArchive.stripCommonRootFolder(rawEntries)

        return try queue.sync {
            let projectId: String
            var existingProject: HTMLProject?

            if let targetId = targetProjectId, !targetId.isEmpty {
                let cleanId = sanitizeProjectId(targetId)
                guard !cleanId.isEmpty else { throw ProjectStoreError.invalidProjectId(targetId) }
                projectId = cleanId
                existingProject = unsafeLoadProject(id: cleanId)
            } else {
                projectId = generateUniqueProjectId(from: defaultName)
            }

            let dir = projectDirectoryURL(id: projectId)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

            if replaceExisting, let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items where item.lastPathComponent != Self.metadataFilename {
                    try? fileManager.removeItem(at: item)
                }
            }

            for entry in entries {
                if let cleanPath = try? sanitizeRelativePath(entry.path) {
                    try unsafeWriteFile(projectId: projectId, cleanPath: cleanPath, data: entry.data)
                }
            }

            let htmlFiles = entries.map(\.path).filter {
                let lower = $0.lowercased()
                return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            }
            let detectedEntry = htmlFiles.first(where: { $0.lowercased() == "index.html" })
                ?? htmlFiles.sorted(by: { $0.count < $1.count }).first
                ?? "index.html"

            if var project = existingProject {
                if let mode = mode {
                    project.mode = mode
                }
                if !fileManager.fileExists(atPath: dir.appendingPathComponent(project.entryFile).path) {
                    project.entryFile = detectedEntry
                }
                project.updatedAt = Date()
                try unsafeSaveMetadata(project)
            } else {
                let inferredMode = mode ?? inferMode(entries: entries)
                let project = HTMLProject(
                    id: projectId,
                    name: defaultName.isEmpty ? "导入的项目" : defaultName,
                    description: "从 ZIP 归档导入 (\(entries.count) 个文件)",
                    mode: inferredMode,
                    entryFile: detectedEntry,
                    tags: ["ZIP导入"]
                )
                try unsafeSaveMetadata(project)
            }

            return try unsafeRecomputeAndSave(id: projectId, touchUpdatedAt: true)
        }
    }

    func importSingleHTML(data: Data, filename: String, mode: ProjectMode? = nil) throws -> HTMLProject {
        let baseName = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
        let title = extractHTMLTitle(from: data) ?? (baseName.isEmpty ? "导入的 HTML" : baseName)
        let inferredMode = mode ?? inferModeFromSingleHTML(data: data)
        return try createProject(
            name: title,
            mode: inferredMode,
            description: "导入自 \(filename)",
            tags: [inferredMode == .reader ? "阅读" : "软件"],
            entryFile: "index.html",
            initialFiles: ["index.html": data]
        )
    }

    func exportZip(projectId: String) throws -> Data {
        try queue.sync {
            guard isValidProjectId(projectId) else { throw ProjectStoreError.invalidProjectId(projectId) }
            guard unsafeLoadProject(id: projectId) != nil else { throw ProjectStoreError.projectNotFound(projectId) }
            let nodes = try unsafeListFiles(projectId: projectId)
            let dir = projectDirectoryURL(id: projectId)
            var entries: [ZipEntry] = []
            for node in nodes {
                let url = dir.appendingPathComponent(node.relativePath)
                if let fileData = try? Data(contentsOf: url) {
                    entries.append(ZipEntry(path: node.relativePath, data: fileData))
                }
            }
            return ZipArchive.create(entries: entries)
        }
    }

    func buildManifest(deviceId: String, deviceName: String) -> SyncManifest {
        queue.sync {
            let projects = unsafeListProjects()
            let manifests: [ProjectManifest] = projects.compactMap { project in
                let files = (try? unsafeListFiles(projectId: project.id)) ?? []
                return ProjectManifest(project: project, files: files)
            }
            return SyncManifest(
                deviceId: deviceId,
                deviceName: deviceName,
                generatedAt: Date(),
                projects: manifests
            )
        }
    }

    func recomputeProjectStats(id: String) throws -> HTMLProject {
        try queue.sync {
            try unsafeRecomputeAndSave(id: id, touchUpdatedAt: false)
        }
    }

    func totalStorageBytes() -> Int64 {
        listProjects().reduce(0) { $0 + $1.totalBytes }
    }

    func seedStarterProjectsIfNeeded() {
        let existing = listProjects()
        guard existing.isEmpty else { return }

        _ = try? createProject(
            id: "welcome-guide",
            name: "HTMLHub 使用与 Agent 指南",
            mode: .reader,
            description: "内置 HTML 阅读示例，包含局域网同步与 AI Agent 在线修改完整说明",
            tags: ["指南", "阅读示例"],
            entryFile: "index.html",
            initialFiles: ["index.html": Data(Self.welcomeGuideHTML.utf8)]
        )

        _ = try? createProject(
            id: "pomodoro-app",
            name: "专注番茄钟 & 任务板",
            mode: .app,
            description: "内置交互式 HTML5 软件示例，支持本地存储、计时器与清单管理",
            tags: ["效率", "HTML软件"],
            entryFile: "index.html",
            initialFiles: ["index.html": Data(Self.pomodoroAppHTML.utf8)]
        )
    }

    // MARK: - Internal (Queue-Protected)

    private func unsafeListProjects() -> [HTMLProject] {
        guard let dirs = try? fileManager.contentsOfDirectory(
            at: projectsRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [HTMLProject] = []
        for dir in dirs {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let id = dir.lastPathComponent
            if let project = unsafeLoadProject(id: id) {
                result.append(project)
            } else {
                // Auto-adopt manually copied folder from iOS Files app
                if let adopted = try? unsafeAdoptExternalFolder(id: id) {
                    result.append(adopted)
                }
            }
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func unsafeAdoptExternalFolder(id: String) throws -> HTMLProject {
        let files = try unsafeListFiles(projectId: id)
        let entry = files.first(where: { $0.relativePath.lowercased() == "index.html" })?.relativePath
            ?? files.first(where: { $0.relativePath.lowercased().hasSuffix(".html") })?.relativePath
            ?? "index.html"
        let project = HTMLProject(
            id: id,
            name: id,
            description: "从文件 App 同步目录自动识别",
            mode: .app,
            entryFile: entry,
            tags: ["本地目录"]
        )
        try unsafeSaveMetadata(project)
        return try unsafeRecomputeAndSave(id: id, touchUpdatedAt: false)
    }

    private func unsafeLoadProject(id: String) -> HTMLProject? {
        let metaURL = projectDirectoryURL(id: id).appendingPathComponent(Self.metadataFilename)
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? decoder.decode(HTMLProject.self, from: data)
    }

    private func unsafeSaveMetadata(_ project: HTMLProject) throws {
        let dir = projectDirectoryURL(id: project.id)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent(Self.metadataFilename)
        let data = try encoder.encode(project)
        try data.write(to: metaURL, options: .atomic)
    }

    private func unsafeWriteFile(projectId: String, cleanPath: String, data: Data) throws {
        let targetURL = projectDirectoryURL(id: projectId).appendingPathComponent(cleanPath)
        let parentDir = targetURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try data.write(to: targetURL, options: .atomic)
    }

    private func unsafeListFiles(projectId: String) throws -> [ProjectFileNode] {
        let dir = projectDirectoryURL(id: projectId)
        guard fileManager.fileExists(atPath: dir.path) else {
            throw ProjectStoreError.projectNotFound(projectId)
        }

        let basePath = dir.standardizedFileURL.path
        var nodes: [ProjectFileNode] = []

        if let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                if name == Self.metadataFilename || name == ".DS_Store" {
                    continue
                }
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }

                let fullPath = fileURL.standardizedFileURL.path
                guard fullPath.hasPrefix(basePath) else { continue }
                var relPath = String(fullPath.dropFirst(basePath.count))
                if relPath.hasPrefix("/") {
                    relPath = String(relPath.dropFirst())
                }

                let fileData = (try? Data(contentsOf: fileURL)) ?? Data()
                let digest = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
                let size = Int64(values?.fileSize ?? fileData.count)
                let modDate = values?.contentModificationDate ?? Date()

                nodes.append(
                    ProjectFileNode(
                        relativePath: relPath,
                        size: size,
                        modifiedAt: modDate,
                        sha256: digest,
                        mimeType: MIMEType.forPath(relPath),
                        isText: MIMEType.isTextPath(relPath)
                    )
                )
            }
        }

        return nodes.sorted { $0.relativePath < $1.relativePath }
    }

    private func unsafeRecomputeAndSave(id: String, touchUpdatedAt: Bool) throws -> HTMLProject {
        guard var project = unsafeLoadProject(id: id) else {
            throw ProjectStoreError.projectNotFound(id)
        }
        let files = try unsafeListFiles(projectId: id)
        project.fileCount = files.count
        project.totalBytes = files.reduce(0) { $0 + $1.size }
        let manifestFingerprint = files.map { "\($0.relativePath):\($0.sha256)" }.joined(separator: "\n")
        project.revision = SHA256.hash(data: Data(manifestFingerprint.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        if touchUpdatedAt {
            project.updatedAt = Date()
        }
        try unsafeSaveMetadata(project)
        return project
    }

    // MARK: - Validation & Detection

    func sanitizeRelativePath(_ raw: String) throws -> String {
        var path = raw.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") {
            path = String(path.dropFirst())
        }
        while path.hasPrefix("./") {
            path = String(path.dropFirst(2))
        }
        if path.isEmpty || path.contains("\0") || path == Self.metadataFilename {
            throw ProjectStoreError.invalidPath(raw)
        }
        let segments = path.split(separator: "/")
        for seg in segments {
            if seg == ".." || seg == "." || seg == Self.metadataFilename {
                throw ProjectStoreError.invalidPath(raw)
            }
        }
        return segments.joined(separator: "/")
    }

    private func isValidProjectId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 80 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func sanitizeProjectId(_ raw: String) -> String {
        let lower = raw.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped)
            .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return String(collapsed.prefix(48))
    }

    private func generateUniqueProjectId(from name: String) -> String {
        let base = sanitizeProjectId(name)
        let prefix = base.isEmpty ? "html" : base
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        return "\(prefix)-\(suffix)"
    }

    private func extractHTMLTitle(from data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let titleRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let trimmed = text[titleRange].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func inferMode(entries: [ZipEntry]) -> ProjectMode {
        let hasJS = entries.contains {
            let l = $0.path.lowercased()
            return l.hasSuffix(".js") || l.hasSuffix(".mjs") || l.hasSuffix(".wasm")
        }
        if hasJS { return .app }
        if let firstHTML = entries.first(where: { $0.path.lowercased().hasSuffix(".html") }) {
            return inferModeFromSingleHTML(data: firstHTML.data)
        }
        return .app
    }

    private func inferModeFromSingleHTML(data: Data) -> ProjectMode {
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return .app }
        let interactiveSignals = ["<script", "<canvas", "<input", "<button", "addeventlistener", "localstorage"]
        let score = interactiveSignals.filter { text.contains($0) }.count
        return score >= 2 ? .app : .reader
    }

    // MARK: - Starter Templates

    static func makeBlankAppHTML(title: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
          <title>\(title)</title>
          <style>
            * { box-sizing: border-box; }
            body {
              margin: 0;
              min-height: 100vh;
              display: grid;
              place-items: center;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              background: linear-gradient(135deg, #0f172a, #1e293b);
              color: #f8fafc;
              padding: 24px;
            }
            .card {
              width: 100%;
              max-width: 420px;
              background: rgba(255,255,255,0.08);
              border: 1px solid rgba(255,255,255,0.14);
              border-radius: 20px;
              padding: 28px;
              text-align: center;
              backdrop-filter: blur(12px);
            }
            button {
              margin-top: 16px;
              padding: 12px 24px;
              border: none;
              border-radius: 12px;
              background: #38bdf8;
              color: #0f172a;
              font-size: 16px;
              font-weight: 600;
            }
          </style>
        </head>
        <body>
          <div class="card">
            <h1>\(title)</h1>
            <p id="counter">点击次数：0</p>
            <button onclick="inc()">点击测试交互</button>
          </div>
          <script>
            let count = Number(localStorage.getItem('demo_count') || 0);
            const el = document.getElementById('counter');
            const render = () => el.textContent = '点击次数：' + count;
            render();
            function inc() {
              count++;
              localStorage.setItem('demo_count', String(count));
              render();
              console.log('Counter updated:', count);
            }
          </script>
        </body>
        </html>
        """
    }

    static func makeBlankReaderHTML(title: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(title)</title>
          <style>
            body {
              max-width: 720px;
              margin: 0 auto;
              padding: 28px 20px 80px;
              font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", serif;
              line-height: 1.8;
              color: #1f2937;
            }
            h1, h2 { line-height: 1.35; }
            blockquote {
              margin: 20px 0;
              padding: 12px 16px;
              border-left: 4px solid #4a66f1;
              background: rgba(74, 102, 241, 0.08);
              border-radius: 0 8px 8px 0;
            }
          </style>
        </head>
        <body>
          <article>
            <h1>\(title)</h1>
            <p>这是一篇新建的 HTML 阅读文档。你可以在 iPhone 上直接编辑，或者让同局域网的 AI Agent 在线修改并实时热重载。</p>
            <h2>支持特性</h2>
            <blockquote>点击页面任意位置可呼出阅读控制栏，调节字号、主题、目录大纲并自动记忆阅读进度。</blockquote>
          </article>
        </body>
        </html>
        """
    }

    static let welcomeGuideHTML = """
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>HTMLHub 使用与 Agent 指南</title>
      <style>
        body {
          max-width: 740px;
          margin: 0 auto;
          padding: 28px 20px 96px;
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
          line-height: 1.85;
          color: #1e293b;
        }
        .badge {
          display: inline-block;
          padding: 4px 10px;
          border-radius: 999px;
          background: #e0e7ff;
          color: #3730a3;
          font-size: 13px;
          font-weight: 600;
        }
        h1 { font-size: 28px; margin: 12px 0 8px; }
        h2 { margin-top: 32px; border-bottom: 1px solid #e2e8f0; padding-bottom: 6px; }
        code {
          background: #f1f5f9;
          padding: 2px 6px;
          border-radius: 6px;
          font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
          font-size: 0.9em;
        }
        pre {
          background: #0f172a;
          color: #e2e8f0;
          padding: 14px 16px;
          border-radius: 12px;
          overflow-x: auto;
          line-height: 1.5;
        }
        pre code { background: transparent; color: inherit; padding: 0; }
        .tip {
          background: #eff6ff;
          border-left: 4px solid #3b82f6;
          padding: 12px 16px;
          border-radius: 0 10px 10px 0;
          margin: 18px 0;
        }
      </style>
    </head>
    <body>
      <span class="badge">HTMLHub 内置阅读示例</span>
      <h1>欢迎使用 HTMLHub</h1>
      <p>HTMLHub 是一款专为 iOS 设计的本地 HTML 软件运行器、HTML 内容阅读器与局域网 Agent 协作终端。</p>

      <h2>1. HTML 软件与阅读双模式</h2>
      <p><strong>HTML 软件模式</strong> 通过内置本地 HTTP 服务器加载（支持 ES Module、Fetch、LocalStorage、Canvas、WebAudio 等完整 Web 能力），采用全屏沉浸式界面并提供可收起的悬浮胶囊控制按钮。</p>
      <p><strong>HTML 阅读模式</strong> 提供字号缩放、纯净白/护眼纸/深色夜读主题切换、自动目录提取（H1~H4）与滚动进度自动记忆。</p>
      <div class="tip">试试点击顶部目录按钮，或切换「护眼纸 / 深色夜读」主题，体验阅读增强功能。</div>

      <h2>2. 同局域网设备同步</h2>
      <p>切换到「局域网同步」标签页，HTMLHub 会通过 Bonjour (mDNS) 自动发现在同一 Wi-Fi 下的其他 HTMLHub 设备。系统会基于每个文件的 SHA-256 哈希和更新时间进行增量比对，支持一键双向同步、推送或拉取。</p>

      <h2>3. 同局域网 Agent 在线修改与上传</h2>
      <p>切换到「Agent 在线」标签页，一键复制包含局域网地址与 Token 的 Agent 提示词，直接发送给 Claude Code、Cursor、Codex、Antigravity 等 AI Agent，或使用仓库附带的 MCP Server / Python CLI。</p>
      <pre><code># 示例：局域网 Agent 直接给页面打补丁并触发手机端实时热重载
    curl -X PATCH "http://&lt;iPhone-IP&gt;:8765/api/v1/projects/pomodoro-app/files/index.html" \\
      -H "Authorization: Bearer &lt;TOKEN&gt;" \\
      -H "Content-Type: application/json" \\
      -d '{"edits":[{"oldText":"专注番茄钟","newText":"AI 实时修改的番茄钟"}]}'</code></pre>

      <h2>4. 局域网 Web 工作台</h2>
      <p>在电脑浏览器直接打开 <code>http://&lt;iPhone-IP&gt;:8765/</code>，即可拖拽上传 HTML/ZIP、在线修改代码、实时预览并查看手机 WebView 控制台日志。</p>
    </body>
    </html>
    """

    static let pomodoroAppHTML = """
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
      <title>专注番茄钟 & 任务板</title>
      <style>
        :root {
          --bg: #0b1120;
          --card: #111c33;
          --accent: #38bdf8;
          --accent2: #818cf8;
          --text: #f8fafc;
          --muted: #94a3b8;
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif;
          background: radial-gradient(circle at top, #172554 0%, var(--bg) 60%);
          color: var(--text);
          min-height: 100vh;
          padding: max(20px, env(safe-area-inset-top)) 18px max(28px, env(safe-area-inset-bottom));
        }
        .wrap { max-width: 480px; margin: 0 auto; }
        header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 18px; }
        h1 { font-size: 22px; margin: 0; }
        .pill { font-size: 12px; color: var(--accent); background: rgba(56,189,248,0.14); padding: 4px 10px; border-radius: 999px; }
        .card {
          background: rgba(17, 28, 51, 0.85);
          border: 1px solid rgba(148, 163, 184, 0.16);
          border-radius: 22px;
          padding: 22px;
          margin-bottom: 16px;
          backdrop-filter: blur(12px);
        }
        .timer {
          font-size: 64px;
          font-weight: 700;
          text-align: center;
          font-variant-numeric: tabular-nums;
          letter-spacing: 2px;
          margin: 8px 0 18px;
          background: linear-gradient(90deg, var(--accent), var(--accent2));
          -webkit-background-clip: text;
          -webkit-text-fill-color: transparent;
        }
        .modes, .actions { display: flex; gap: 10px; justify-content: center; }
        .modes button {
          flex: 1;
          padding: 8px 10px;
          border-radius: 12px;
          border: 1px solid rgba(148,163,184,0.2);
          background: transparent;
          color: var(--muted);
          font-weight: 600;
        }
        .modes button.active { background: rgba(56,189,248,0.18); color: var(--accent); border-color: var(--accent); }
        .actions { margin-top: 16px; }
        .btn-primary {
          flex: 1;
          padding: 13px;
          border: none;
          border-radius: 14px;
          background: linear-gradient(135deg, var(--accent), var(--accent2));
          color: #0b1120;
          font-size: 16px;
          font-weight: 700;
        }
        .btn-secondary {
          padding: 13px 18px;
          border: 1px solid rgba(148,163,184,0.25);
          border-radius: 14px;
          background: transparent;
          color: var(--text);
          font-weight: 600;
        }
        .task-input { display: flex; gap: 8px; margin-bottom: 14px; }
        .task-input input {
          flex: 1;
          padding: 11px 14px;
          border-radius: 12px;
          border: 1px solid rgba(148,163,184,0.22);
          background: rgba(15,23,42,0.7);
          color: var(--text);
          font-size: 15px;
        }
        .task-item {
          display: flex;
          align-items: center;
          justify-content: space-between;
          padding: 11px 12px;
          border-radius: 12px;
          background: rgba(15,23,42,0.55);
          margin-bottom: 8px;
        }
        .task-item.done span { text-decoration: line-through; color: var(--muted); }
        .task-left { display: flex; align-items: center; gap: 10px; flex: 1; }
        .del { background: none; border: none; color: #f87171; font-size: 14px; padding: 4px 8px; }
      </style>
    </head>
    <body>
      <div class="wrap">
        <header>
          <h1>专注番茄钟</h1>
          <span class="pill">本地离线可运行</span>
        </header>
        <div class="card">
          <div class="modes">
            <button class="active" onclick="setMode(25, this)">专注 25m</button>
            <button onclick="setMode(5, this)">短休 5m</button>
            <button onclick="setMode(15, this)">长休 15m</button>
          </div>
          <div class="timer" id="display">25:00</div>
          <div class="actions">
            <button class="btn-primary" id="toggleBtn" onclick="toggleTimer()">开始专注</button>
            <button class="btn-secondary" onclick="resetTimer()">重置</button>
          </div>
        </div>
        <div class="card">
          <div class="task-input">
            <input id="newTask" placeholder="添加今日任务..." onkeydown="if(event.key==='Enter') addTask()" />
            <button class="btn-secondary" onclick="addTask()">添加</button>
          </div>
          <div id="taskList"></div>
        </div>
      </div>
      <script>
        let baseSeconds = 25 * 60;
        let remaining = baseSeconds;
        let timerId = null;

        function fmt(sec) {
          const m = String(Math.floor(sec / 60)).padStart(2, '0');
          const s = String(sec % 60).padStart(2, '0');
          return `${m}:${s}`;
        }
        function renderTime() { document.getElementById('display').textContent = fmt(remaining); }
        function setMode(mins, btn) {
          document.querySelectorAll('.modes button').forEach(b => b.classList.remove('active'));
          btn.classList.add('active');
          stopTimer();
          baseSeconds = mins * 60;
          remaining = baseSeconds;
          renderTime();
        }
        function stopTimer() {
          if (timerId) { clearInterval(timerId); timerId = null; }
          document.getElementById('toggleBtn').textContent = '开始专注';
        }
        function toggleTimer() {
          if (timerId) { stopTimer(); return; }
          document.getElementById('toggleBtn').textContent = '暂停';
          timerId = setInterval(() => {
            if (remaining > 0) { remaining--; renderTime(); }
            else { stopTimer(); alert('时间到！完成一个专注周期。'); }
          }, 1000);
        }
        function resetTimer() { stopTimer(); remaining = baseSeconds; renderTime(); }

        let tasks = JSON.parse(localStorage.getItem('htmlhub_pomodoro_tasks') || 'null') || [
          { id: 1, text: '试用局域网 Agent 在线修改此页面', done: false },
          { id: 2, text: '测试同局域网设备同步功能', done: false }
        ];
        function saveTasks() { localStorage.setItem('htmlhub_pomodoro_tasks', JSON.stringify(tasks)); }
        function renderTasks() {
          const box = document.getElementById('taskList');
          box.innerHTML = tasks.map(t => `
            <div class="task-item ${t.done ? 'done' : ''}">
              <label class="task-left">
                <input type="checkbox" ${t.done ? 'checked' : ''} onchange="toggleTask(${t.id})" />
                <span>${t.text.replace(/</g, '&lt;')}</span>
              </label>
              <button class="del" onclick="deleteTask(${t.id})">删除</button>
            </div>
          `).join('');
        }
        function addTask() {
          const input = document.getElementById('newTask');
          const text = input.value.trim();
          if (!text) return;
          tasks.unshift({ id: Date.now(), text, done: false });
          input.value = '';
          saveTasks();
          renderTasks();
          console.log('Added task:', text);
        }
        function toggleTask(id) {
          tasks = tasks.map(t => t.id === id ? { ...t, done: !t.done } : t);
          saveTasks();
          renderTasks();
        }
        function deleteTask(id) {
          tasks = tasks.filter(t => t.id !== id);
          saveTasks();
          renderTasks();
        }
        renderTime();
        renderTasks();
      </script>
    </body>
    </html>
    """
}
