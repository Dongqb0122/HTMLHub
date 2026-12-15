import Foundation

enum ProjectMode: String, Codable, CaseIterable, Identifiable {
    case app
    case reader

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .app: return "HTML 软件"
        case .reader: return "HTML 阅读"
        }
    }

    var shortLabel: String {
        switch self {
        case .app: return "软件"
        case .reader: return "阅读"
        }
    }

    var iconName: String {
        switch self {
        case .app: return "app.dashed"
        case .reader: return "book.pages"
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case original
    case light
    case sepia
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return "原始样式"
        case .light: return "纯净白"
        case .sepia: return "护眼纸"
        case .dark: return "深色夜读"
        }
    }
}

struct ReaderPreferences: Codable, Equatable {
    var fontScale: Double
    var theme: ReaderTheme
    var lineHeight: Double
    var keepAwake: Bool
    var showFloatingButton: Bool

    init(
        fontScale: Double = 1.0,
        theme: ReaderTheme = .original,
        lineHeight: Double = 1.65,
        keepAwake: Bool = false,
        showFloatingButton: Bool = true
    ) {
        self.fontScale = fontScale
        self.theme = theme
        self.lineHeight = lineHeight
        self.keepAwake = keepAwake
        self.showFloatingButton = showFloatingButton
    }
}

struct HTMLProject: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var description: String
    var mode: ProjectMode
    var entryFile: String
    var tags: [String]
    var isFavorite: Bool
    var createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
    var readingProgress: Double
    var revision: String
    var fileCount: Int
    var totalBytes: Int64
    var readerPreferences: ReaderPreferences

    init(
        id: String,
        name: String,
        description: String = "",
        mode: ProjectMode = .app,
        entryFile: String = "index.html",
        tags: [String] = [],
        isFavorite: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        readingProgress: Double = 0,
        revision: String = "",
        fileCount: Int = 0,
        totalBytes: Int64 = 0,
        readerPreferences: ReaderPreferences = ReaderPreferences()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.mode = mode
        self.entryFile = entryFile
        self.tags = tags
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = lastOpenedAt
        self.readingProgress = readingProgress
        self.revision = revision
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.readerPreferences = readerPreferences
    }
}

enum JSONCoding {
    static let iso8601WithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let iso8601Standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func makeEncoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(iso8601WithFractional.string(from: date))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            if let date = iso8601WithFractional.date(from: str) {
                return date
            }
            if let date = iso8601Standard.date(from: str) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(str)"
            )
        }
        return decoder
    }
}
