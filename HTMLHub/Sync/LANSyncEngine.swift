import Foundation

enum LANSyncError: LocalizedError {
    case invalidURL(String)
    case httpError(Int, String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "无效的对端地址: \(url)"
        case .httpError(let code, let msg): return "同步请求失败 (HTTP \(code)): \(msg)"
        case .invalidResponse(let msg): return "对端返回异常: \(msg)"
        }
    }
}

final class LANSyncEngine {
    private let session: URLSession
    private let decoder = JSONCoding.makeDecoder()
    private let encoder = JSONCoding.makeEncoder(pretty: false)

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func fetchRemoteManifest(baseURL: String, token: String?) async throws -> SyncManifest {
        let data = try await sendRequest(
            baseURL: baseURL,
            path: "/api/v1/sync/manifest",
            method: "GET",
            token: token
        )
        return try decoder.decode(SyncManifest.self, from: data)
    }

    func computeDiff(local: SyncManifest, remote: SyncManifest) -> [ProjectSyncDiff] {
        let localMap = Dictionary(uniqueKeysWithValues: local.projects.map { ($0.project.id, $0) })
        let remoteMap = Dictionary(uniqueKeysWithValues: remote.projects.map { ($0.project.id, $0) })
        let allIds = Set(localMap.keys).union(remoteMap.keys).sorted()

        var diffs: [ProjectSyncDiff] = []
        for id in allIds {
            let l = localMap[id]
            let r = remoteMap[id]

            switch (l, r) {
            case (.some(let lm), .none):
                diffs.append(ProjectSyncDiff(
                    projectId: id,
                    name: lm.project.name,
                    action: .pushNew,
                    localUpdatedAt: lm.project.updatedAt,
                    remoteUpdatedAt: nil,
                    localRevision: lm.project.revision,
                    remoteRevision: nil,
                    filesToUpload: lm.files.count,
                    filesToDownload: 0,
                    summary: "仅本机存在 (\(lm.files.count) 文件)"
                ))

            case (.none, .some(let rm)):
                diffs.append(ProjectSyncDiff(
                    projectId: id,
                    name: rm.project.name,
                    action: .pullNew,
                    localUpdatedAt: nil,
                    remoteUpdatedAt: rm.project.updatedAt,
                    localRevision: nil,
                    remoteRevision: rm.project.revision,
                    filesToUpload: 0,
                    filesToDownload: rm.files.count,
                    summary: "仅对端存在 (\(rm.files.count) 文件)"
                ))

            case (.some(let lm), .some(let rm)):
                let localHashes = Dictionary(uniqueKeysWithValues: lm.files.map { ($0.relativePath, $0.sha256) })
                let remoteHashes = Dictionary(uniqueKeysWithValues: rm.files.map { ($0.relativePath, $0.sha256) })

                if localHashes == remoteHashes && lm.project.name == rm.project.name && lm.project.mode == rm.project.mode {
                    diffs.append(ProjectSyncDiff(
                        projectId: id,
                        name: lm.project.name,
                        action: .upToDate,
                        localUpdatedAt: lm.project.updatedAt,
                        remoteUpdatedAt: rm.project.updatedAt,
                        localRevision: lm.project.revision,
                        remoteRevision: rm.project.revision,
                        filesToUpload: 0,
                        filesToDownload: 0,
                        summary: "内容一致，无需同步"
                    ))
                } else if lm.project.updatedAt >= rm.project.updatedAt {
                    let changedCount = lm.files.filter { remoteHashes[$0.relativePath] != $0.sha256 }.count
                    diffs.append(ProjectSyncDiff(
                        projectId: id,
                        name: lm.project.name,
                        action: .pushUpdate,
                        localUpdatedAt: lm.project.updatedAt,
                        remoteUpdatedAt: rm.project.updatedAt,
                        localRevision: lm.project.revision,
                        remoteRevision: rm.project.revision,
                        filesToUpload: max(changedCount, 1),
                        filesToDownload: 0,
                        summary: "本机较新，待推送 \(changedCount) 个变更文件"
                    ))
                } else {
                    let changedCount = rm.files.filter { localHashes[$0.relativePath] != $0.sha256 }.count
                    diffs.append(ProjectSyncDiff(
                        projectId: id,
                        name: rm.project.name,
                        action: .pullUpdate,
                        localUpdatedAt: lm.project.updatedAt,
                        remoteUpdatedAt: rm.project.updatedAt,
                        localRevision: lm.project.revision,
                        remoteRevision: rm.project.revision,
                        filesToUpload: 0,
                        filesToDownload: max(changedCount, 1),
                        summary: "对端较新，待拉取 \(changedCount) 个变更文件"
                    ))
                }

            case (.none, .none):
                break
            }
        }
        return diffs
    }

    func pullProject(
        remoteManifest: ProjectManifest,
        from baseURL: String,
        token: String?,
        store: ProjectStore
    ) async throws -> Int {
        let projectId = remoteManifest.project.id
        _ = try store.upsertProjectFromSync(project: remoteManifest.project)

        let localFiles = (try? store.listFiles(projectId: projectId)) ?? []
        let localHashMap = Dictionary(uniqueKeysWithValues: localFiles.map { ($0.relativePath, $0.sha256) })
        let remotePathSet = Set(remoteManifest.files.map(\.relativePath))

        var transferred = 0
        for remoteFile in remoteManifest.files {
            if localHashMap[remoteFile.relativePath] == remoteFile.sha256 {
                continue
            }
            let encodedPath = encodeFilePath(remoteFile.relativePath)
            let fileData = try await sendRequest(
                baseURL: baseURL,
                path: "/api/v1/projects/\(projectId)/files/\(encodedPath)",
                method: "GET",
                token: token
            )
            _ = try store.writeFile(projectId: projectId, relativePath: remoteFile.relativePath, data: fileData)
            transferred += 1
        }

        // Remove stale files not present on remote
        for localFile in localFiles where !remotePathSet.contains(localFile.relativePath) {
            _ = try store.deleteFile(projectId: projectId, relativePath: localFile.relativePath)
        }

        _ = try store.updateProjectMetadata(
            id: projectId,
            name: remoteManifest.project.name,
            mode: remoteManifest.project.mode,
            description: remoteManifest.project.description,
            entryFile: remoteManifest.project.entryFile,
            tags: remoteManifest.project.tags,
            updatedAtOverride: remoteManifest.project.updatedAt
        )
        _ = try store.recomputeProjectStats(id: projectId)
        return transferred
    }

    func pushProject(
        localManifest: ProjectManifest,
        remoteManifest: ProjectManifest?,
        to baseURL: String,
        token: String?,
        store: ProjectStore
    ) async throws -> Int {
        let project = localManifest.project
        let projectId = project.id

        if remoteManifest == nil {
            struct CreatePayload: Encodable {
                let id: String
                let name: String
                let mode: ProjectMode
                let description: String
                let tags: [String]
                let entryFile: String
                let files: [String: String]
            }
            let createBody = try encoder.encode(CreatePayload(
                id: project.id,
                name: project.name,
                mode: project.mode,
                description: project.description,
                tags: project.tags,
                entryFile: project.entryFile,
                files: [:]
            ))
            _ = try await sendRequest(
                baseURL: baseURL,
                path: "/api/v1/projects",
                method: "POST",
                token: token,
                contentType: "application/json",
                body: createBody
            )
        }

        let remoteFiles = remoteManifest?.files ?? []
        let remoteHashMap = Dictionary(uniqueKeysWithValues: remoteFiles.map { ($0.relativePath, $0.sha256) })
        let localPathSet = Set(localManifest.files.map(\.relativePath))

        var transferred = 0
        for localFile in localManifest.files {
            if remoteHashMap[localFile.relativePath] == localFile.sha256 {
                continue
            }
            let fileData = try store.readFile(projectId: projectId, relativePath: localFile.relativePath)
            let encodedPath = encodeFilePath(localFile.relativePath)
            _ = try await sendRequest(
                baseURL: baseURL,
                path: "/api/v1/projects/\(projectId)/files/\(encodedPath)",
                method: "PUT",
                token: token,
                contentType: "application/octet-stream",
                body: fileData
            )
            transferred += 1
        }

        for remoteFile in remoteFiles where !localPathSet.contains(remoteFile.relativePath) {
            let encodedPath = encodeFilePath(remoteFile.relativePath)
            _ = try await sendRequest(
                baseURL: baseURL,
                path: "/api/v1/projects/\(projectId)/files/\(encodedPath)",
                method: "DELETE",
                token: token
            )
        }

        struct MetaPayload: Encodable {
            let name: String
            let mode: ProjectMode
            let description: String
            let entryFile: String
            let tags: [String]
        }
        let metaBody = try encoder.encode(MetaPayload(
            name: project.name,
            mode: project.mode,
            description: project.description,
            entryFile: project.entryFile,
            tags: project.tags
        ))
        _ = try await sendRequest(
            baseURL: baseURL,
            path: "/api/v1/projects/\(projectId)",
            method: "PATCH",
            token: token,
            contentType: "application/json",
            body: metaBody
        )

        return transferred
    }

    func syncBidirectional(
        peerBaseURL: String,
        token: String?,
        deviceId: String,
        deviceName: String,
        store: ProjectStore
    ) async throws -> SyncResultSummary {
        let local = store.buildManifest(deviceId: deviceId, deviceName: deviceName)
        let remote = try await fetchRemoteManifest(baseURL: peerBaseURL, token: token)
        let diffs = computeDiff(local: local, remote: remote)

        let localMap = Dictionary(uniqueKeysWithValues: local.projects.map { ($0.project.id, $0) })
        let remoteMap = Dictionary(uniqueKeysWithValues: remote.projects.map { ($0.project.id, $0) })

        var pushed = 0
        var pulled = 0
        var skipped = 0
        var filesCount = 0
        var errors: [String] = []

        for diff in diffs {
            do {
                switch diff.action {
                case .pushNew, .pushUpdate:
                    if let lm = localMap[diff.projectId] {
                        filesCount += try await pushProject(
                            localManifest: lm,
                            remoteManifest: remoteMap[diff.projectId],
                            to: peerBaseURL,
                            token: token,
                            store: store
                        )
                        pushed += 1
                    }
                case .pullNew, .pullUpdate:
                    if let rm = remoteMap[diff.projectId] {
                        filesCount += try await pullProject(
                            remoteManifest: rm,
                            from: peerBaseURL,
                            token: token,
                            store: store
                        )
                        pulled += 1
                    }
                case .upToDate:
                    skipped += 1
                }
            } catch {
                errors.append("\(diff.name): \(error.localizedDescription)")
            }
        }

        return SyncResultSummary(
            pushedProjects: pushed,
            pulledProjects: pulled,
            skippedProjects: skipped,
            transferredFiles: filesCount,
            errors: errors
        )
    }

    func pushAll(
        peerBaseURL: String,
        token: String?,
        deviceId: String,
        deviceName: String,
        store: ProjectStore
    ) async throws -> SyncResultSummary {
        let local = store.buildManifest(deviceId: deviceId, deviceName: deviceName)
        let remote = try await fetchRemoteManifest(baseURL: peerBaseURL, token: token)
        let remoteMap = Dictionary(uniqueKeysWithValues: remote.projects.map { ($0.project.id, $0) })

        var pushed = 0
        var filesCount = 0
        var errors: [String] = []

        for lm in local.projects {
            do {
                filesCount += try await pushProject(
                    localManifest: lm,
                    remoteManifest: remoteMap[lm.project.id],
                    to: peerBaseURL,
                    token: token,
                    store: store
                )
                pushed += 1
            } catch {
                errors.append("\(lm.project.name): \(error.localizedDescription)")
            }
        }

        return SyncResultSummary(
            pushedProjects: pushed,
            pulledProjects: 0,
            skippedProjects: 0,
            transferredFiles: filesCount,
            errors: errors
        )
    }

    func pullAll(
        peerBaseURL: String,
        token: String?,
        store: ProjectStore
    ) async throws -> SyncResultSummary {
        let remote = try await fetchRemoteManifest(baseURL: peerBaseURL, token: token)
        var pulled = 0
        var filesCount = 0
        var errors: [String] = []

        for rm in remote.projects {
            do {
                filesCount += try await pullProject(
                    remoteManifest: rm,
                    from: peerBaseURL,
                    token: token,
                    store: store
                )
                pulled += 1
            } catch {
                errors.append("\(rm.project.name): \(error.localizedDescription)")
            }
        }

        return SyncResultSummary(
            pushedProjects: 0,
            pulledProjects: pulled,
            skippedProjects: 0,
            transferredFiles: filesCount,
            errors: errors
        )
    }

    // MARK: - HTTP Helper

    private func sendRequest(
        baseURL: String,
        path: String,
        method: String,
        token: String?,
        contentType: String? = nil,
        body: Data? = nil
    ) async throws -> Data {
        let trimmedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: trimmedBase + path) else {
            throw LANSyncError.invalidURL(trimmedBase + path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token = token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType = contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LANSyncError.invalidResponse("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPResponse.reasonPhrase(for: http.statusCode)
            throw LANSyncError.httpError(http.statusCode, msg)
        }
        return data
    }

    private func encodeFilePath(_ path: String) -> String {
        path.split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
    }
}
