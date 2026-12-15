import Foundation

struct ConsoleLogEntry: Codable, Identifiable, Equatable {
    let id: String
    let timestamp: Date
    let projectId: String
    let level: String
    let message: String

    init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        projectId: String,
        level: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.projectId = projectId
        self.level = level
        self.message = message
    }
}

struct AgentActivityEntry: Codable, Identifiable, Equatable {
    let id: String
    let timestamp: Date
    let method: String
    let path: String
    let statusCode: Int
    let clientIP: String
    let summary: String

    init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        method: String,
        path: String,
        statusCode: Int,
        clientIP: String,
        summary: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.method = method
        self.path = path
        self.statusCode = statusCode
        self.clientIP = clientIP
        self.summary = summary
    }
}

struct LANPeer: Identifiable, Equatable, Codable {
    var id: String
    var name: String
    var host: String
    var port: Int
    var projectCount: Int
    var isManual: Bool
    var lastSeen: Date

    var baseURLString: String {
        "http://\(host):\(port)"
    }
}

struct ServerSettings: Codable, Equatable {
    var port: UInt16
    var autoStartServer: Bool
    var requireAuth: Bool
    var apiToken: String
    var allowRemoteEdit: Bool
    var allowRemoteJSEval: Bool
    var autoReloadOnChange: Bool
    var keepScreenAwakeWhenServing: Bool
    var deviceName: String

    static func generateToken(length: Int = 12) -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<length).map { _ in chars.randomElement()! })
    }

    static func defaultSettings(deviceName: String) -> ServerSettings {
        ServerSettings(
            port: 8765,
            autoStartServer: true,
            requireAuth: true,
            apiToken: generateToken(),
            allowRemoteEdit: true,
            allowRemoteJSEval: false,
            autoReloadOnChange: true,
            keepScreenAwakeWhenServing: true,
            deviceName: deviceName
        )
    }
}

struct TOCItem: Identifiable, Equatable {
    let id: String
    let level: Int
    let text: String
    let elementId: String
}

enum SyncActionType: String, Codable {
    case pushNew
    case pushUpdate
    case pullNew
    case pullUpdate
    case upToDate

    var displayName: String {
        switch self {
        case .pushNew: return "推送新建"
        case .pushUpdate: return "推送更新"
        case .pullNew: return "拉取新建"
        case .pullUpdate: return "拉取更新"
        case .upToDate: return "已同步"
        }
    }
}

struct ProjectSyncDiff: Identifiable {
    var id: String { projectId }
    let projectId: String
    let name: String
    let action: SyncActionType
    let localUpdatedAt: Date?
    let remoteUpdatedAt: Date?
    let localRevision: String?
    let remoteRevision: String?
    let filesToUpload: Int
    let filesToDownload: Int
    let summary: String
}

struct SyncResultSummary {
    let pushedProjects: Int
    let pulledProjects: Int
    let skippedProjects: Int
    let transferredFiles: Int
    let errors: [String]
}

enum ByteCountFormatterHelper {
    static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
