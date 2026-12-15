import Foundation

struct HTTPRequest {
    let method: String
    let rawTarget: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]
    let body: Data
    let clientIP: String

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    var bearerToken: String? {
        if let auth = header("authorization") {
            let trimmed = auth.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
        }
        if let apiKey = header("x-api-key"), !apiKey.isEmpty {
            return apiKey.trimmingCharacters(in: .whitespaces)
        }
        if let tokenQuery = queryItems["token"], !tokenQuery.isEmpty {
            return tokenQuery
        }
        return nil
    }

    var isLocalhost: Bool {
        let clean = clientIP.lowercased()
        return clean == "127.0.0.1" || clean == "::1" || clean == "::ffff:127.0.0.1" || clean == "localhost"
    }
}

struct HTTPResponse {
    let statusCode: Int
    let statusText: String
    var headers: [String: String]
    let body: Data

    static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 500: return "Internal Server Error"
        default: return "OK"
        }
    }

    func serialize() -> Data {
        var finalHeaders = headers
        finalHeaders["Content-Length"] = "\(body.count)"
        finalHeaders["Connection"] = "close"
        finalHeaders["Access-Control-Allow-Origin"] = "*"
        finalHeaders["Access-Control-Allow-Methods"] = "GET, POST, PUT, PATCH, DELETE, OPTIONS"
        finalHeaders["Access-Control-Allow-Headers"] = "Content-Type, Authorization, X-API-Key, X-Project-Mode, X-Replace"
        if finalHeaders["Cache-Control"] == nil {
            finalHeaders["Cache-Control"] = "no-store, no-cache, must-revalidate"
        }

        var head = "HTTP/1.1 \(statusCode) \(statusText)\r\n"
        for (k, v) in finalHeaders {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"

        var out = Data(head.utf8)
        out.append(body)
        return out
    }

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        do {
            let data = try JSONCoding.makeEncoder(pretty: false).encode(value)
            return HTTPResponse(
                statusCode: status,
                statusText: reasonPhrase(for: status),
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: data
            )
        } catch {
            return .error(status: 500, message: "JSON encoding failed: \(error.localizedDescription)")
        }
    }

    static func jsonObject(_ dict: [String: Any], status: Int = 200) -> HTTPResponse {
        do {
            let data = try JSONSerialization.data(withJSONObject: dict, options: [])
            return HTTPResponse(
                statusCode: status,
                statusText: reasonPhrase(for: status),
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: data
            )
        } catch {
            return .error(status: 500, message: "JSON serialization failed")
        }
    }

    static func html(_ htmlString: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(
            statusCode: status,
            statusText: reasonPhrase(for: status),
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Data(htmlString.utf8)
        )
    }

    static func text(_ textString: String, contentType: String = "text/plain; charset=utf-8", status: Int = 200) -> HTTPResponse {
        HTTPResponse(
            statusCode: status,
            statusText: reasonPhrase(for: status),
            headers: ["Content-Type": contentType],
            body: Data(textString.utf8)
        )
    }

    static func data(_ data: Data, contentType: String, status: Int = 200, extraHeaders: [String: String] = [:]) -> HTTPResponse {
        var headers = extraHeaders
        headers["Content-Type"] = contentType
        return HTTPResponse(
            statusCode: status,
            statusText: reasonPhrase(for: status),
            headers: headers,
            body: data
        )
    }

    static func error(status: Int, message: String) -> HTTPResponse {
        jsonObject(["ok": false, "error": message, "status": status], status: status)
    }

    static func noContent() -> HTTPResponse {
        HTTPResponse(statusCode: 204, statusText: "No Content", headers: [:], body: Data())
    }

    static func redirect(to location: String) -> HTTPResponse {
        HTTPResponse(
            statusCode: 302,
            statusText: "Found",
            headers: ["Location": location],
            body: Data()
        )
    }
}

enum HTTPParseResult {
    case incomplete(needsContinue100: Bool)
    case complete(HTTPRequest)
    case malformed(String)
}

enum HTTPParser {
    static let maxHeaderSize = 64 * 1024
    static let maxBodySize = 120 * 1024 * 1024 // 120 MB
    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A])

    static func parse(buffer: Data, clientIP: String, alreadySentContinue: Bool) -> HTTPParseResult {
        guard let separatorRange = buffer.range(of: headerTerminator) else {
            if buffer.count > maxHeaderSize {
                return .malformed("HTTP headers too large")
            }
            return .incomplete(needsContinue100: false)
        }

        let headerData = buffer.subdata(in: buffer.startIndex..<separatorRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1) else {
            return .malformed("Invalid header encoding")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .malformed("Empty request line")
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .malformed("Invalid request line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let bodyStart = separatorRange.upperBound
        let availableBodyCount = buffer.count - buffer.distance(from: buffer.startIndex, to: bodyStart)

        let isChunked = (headers["transfer-encoding"] ?? "").lowercased().contains("chunked")
        let expectsContinue = (headers["expect"] ?? "").lowercased().contains("100-continue")

        let finalBody: Data
        if isChunked {
            let rawBody = buffer.subdata(in: bodyStart..<buffer.endIndex)
            switch decodeChunkedBody(rawBody) {
            case .incomplete:
                return .incomplete(needsContinue100: expectsContinue && !alreadySentContinue && rawBody.isEmpty)
            case .malformed(let msg):
                return .malformed(msg)
            case .complete(let decoded):
                finalBody = decoded
            }
        } else {
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            if contentLength < 0 || contentLength > maxBodySize {
                return .malformed("Payload too large or invalid Content-Length")
            }
            if availableBodyCount < contentLength {
                let send100 = expectsContinue && !alreadySentContinue && availableBodyCount == 0
                return .incomplete(needsContinue100: send100)
            }
            let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
            finalBody = buffer.subdata(in: bodyStart..<bodyEnd)
        }

        let (decodedPath, queryMap) = parseTarget(rawTarget)
        let request = HTTPRequest(
            method: method,
            rawTarget: rawTarget,
            path: decodedPath,
            queryItems: queryMap,
            headers: headers,
            body: finalBody,
            clientIP: clientIP
        )
        return .complete(request)
    }

    private enum ChunkDecodeResult {
        case incomplete
        case complete(Data)
        case malformed(String)
    }

    private static func decodeChunkedBody(_ data: Data) -> ChunkDecodeResult {
        let crlf = Data([0x0D, 0x0A])
        var output = Data()
        var cursor = data.startIndex

        while true {
            guard let lineEnd = data.range(of: crlf, options: [], in: cursor..<data.endIndex) else {
                return .incomplete
            }
            let sizeLineData = data.subdata(in: cursor..<lineEnd.lowerBound)
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii) else {
                return .malformed("Invalid chunk size line")
            }
            let hexPart = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                return .malformed("Invalid hex chunk size")
            }
            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                // Expect trailing CRLF (or trailers ending in CRLF)
                if data.distance(from: cursor, to: data.endIndex) < 2 {
                    return .incomplete
                }
                return .complete(output)
            }
            if output.count + chunkSize > maxBodySize {
                return .malformed("Chunked payload too large")
            }
            let needed = chunkSize + 2
            if data.distance(from: cursor, to: data.endIndex) < needed {
                return .incomplete
            }
            let chunkEnd = data.index(cursor, offsetBy: chunkSize)
            output.append(data.subdata(in: cursor..<chunkEnd))
            cursor = data.index(chunkEnd, offsetBy: 2)
        }
    }

    private static func parseTarget(_ rawTarget: String) -> (String, [String: String]) {
        let parts = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(parts[0])
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath

        var query: [String: String] = [:]
        if parts.count == 2 {
            let queryStr = String(parts[1])
            for pair in queryStr.split(separator: "&", omittingEmptySubsequences: true) {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let rawKey = String(kv[0]).replacingOccurrences(of: "+", with: " ")
                let key = rawKey.removingPercentEncoding ?? rawKey
                let rawVal = kv.count > 1 ? String(kv[1]).replacingOccurrences(of: "+", with: " ") : ""
                let val = rawVal.removingPercentEncoding ?? rawVal
                query[key] = val
            }
        }
        return (decodedPath, query)
    }
}

struct MultipartPart {
    let name: String
    let filename: String?
    let contentType: String?
    let data: Data
}

enum MultipartParser {
    static func parse(body: Data, contentType: String) -> [MultipartPart] {
        guard let boundary = extractBoundary(from: contentType) else { return [] }
        let delimiter = Data("--\(boundary)".utf8)
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let crlf = Data([0x0D, 0x0A])

        var parts: [MultipartPart] = []
        var searchStart = body.startIndex

        while let boundaryRange = body.range(of: delimiter, options: [], in: searchStart..<body.endIndex) {
            let afterBoundary = boundaryRange.upperBound
            if afterBoundary >= body.endIndex { break }

            // Check closing "--"
            let remainingCount = body.distance(from: afterBoundary, to: body.endIndex)
            if remainingCount >= 2 {
                let nextTwo = body.subdata(in: afterBoundary..<body.index(afterBoundary, offsetBy: 2))
                if nextTwo == Data("--".utf8) {
                    break
                }
            }

            // Skip optional CRLF right after boundary
            var partStart = afterBoundary
            if remainingCount >= 2 {
                let maybeCRLF = body.subdata(in: partStart..<body.index(partStart, offsetBy: 2))
                if maybeCRLF == crlf {
                    partStart = body.index(partStart, offsetBy: 2)
                }
            }

            guard let nextBoundary = body.range(of: delimiter, options: [], in: partStart..<body.endIndex) else {
                break
            }

            var partEnd = nextBoundary.lowerBound
            if body.distance(from: partStart, to: partEnd) >= 2 {
                let tailTwo = body.subdata(in: body.index(partEnd, offsetBy: -2)..<partEnd)
                if tailTwo == crlf {
                    partEnd = body.index(partEnd, offsetBy: -2)
                }
            }

            if let hSep = body.range(of: headerSep, options: [], in: partStart..<partEnd) {
                let hData = body.subdata(in: partStart..<hSep.lowerBound)
                let contentData = body.subdata(in: hSep.upperBound..<partEnd)
                if let hStr = String(data: hData, encoding: .utf8) {
                    var fieldName = ""
                    var filename: String?
                    var partType: String?
                    for line in hStr.components(separatedBy: "\r\n") {
                        let lower = line.lowercased()
                        if lower.hasPrefix("content-disposition:") {
                            fieldName = extractParam(from: line, key: "name") ?? ""
                            filename = extractParam(from: line, key: "filename")
                        } else if lower.hasPrefix("content-type:") {
                            partType = line.dropFirst("content-type:".count).trimmingCharacters(in: .whitespaces)
                        }
                    }
                    if !fieldName.isEmpty {
                        parts.append(MultipartPart(name: fieldName, filename: filename, contentType: partType, data: contentData))
                    }
                }
            }

            searchStart = nextBoundary.lowerBound
        }

        return parts
    }

    private static func extractBoundary(from contentType: String) -> String? {
        for segment in contentType.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var val = String(trimmed.dropFirst("boundary=".count)).trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    private static func extractParam(from header: String, key: String) -> String? {
        let pattern = "\(key)=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(header.startIndex..., in: header)
        guard let match = regex.firstMatch(in: header, range: range),
              let valRange = Range(match.range(at: 1), in: header) else {
            return nil
        }
        return String(header[valRange])
    }
}
