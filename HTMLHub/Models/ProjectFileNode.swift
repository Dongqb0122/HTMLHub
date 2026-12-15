import Foundation

struct ProjectFileNode: Codable, Identifiable, Equatable {
    var id: String { relativePath }
    let relativePath: String
    let size: Int64
    let modifiedAt: Date
    let sha256: String
    let mimeType: String
    let isText: Bool
}

struct ProjectManifest: Codable, Equatable {
    let project: HTMLProject
    let files: [ProjectFileNode]
}

struct SyncManifest: Codable, Equatable {
    let deviceId: String
    let deviceName: String
    let generatedAt: Date
    let projects: [ProjectManifest]
}

struct FilePatchEdit: Codable {
    let oldText: String
    let newText: String
    let replaceAll: Bool?
}

struct BatchFileOperation: Codable {
    let path: String
    let action: String // "upsert" or "delete"
    let content: String?
    let encoding: String? // "utf8" or "base64"
}

enum MIMEType {
    static func forPath(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
        case "json", "map", "webmanifest": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "avif": return "image/avif"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "xml": return "application/xml; charset=utf-8"
        case "txt", "log": return "text/plain; charset=utf-8"
        case "md", "markdown": return "text/markdown; charset=utf-8"
        case "csv": return "text/csv; charset=utf-8"
        case "yaml", "yml": return "text/yaml; charset=utf-8"
        case "wasm": return "application/wasm"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }

    static func isTextPath(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        let textExts: Set<String> = [
            "html", "htm", "css", "js", "mjs", "cjs", "ts", "tsx", "jsx",
            "json", "svg", "xml", "txt", "md", "markdown", "csv", "yaml",
            "yml", "toml", "ini", "conf", "log", "webmanifest", "map"
        ]
        return textExts.contains(ext)
    }
}
