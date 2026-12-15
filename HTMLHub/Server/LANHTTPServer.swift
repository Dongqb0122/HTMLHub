import Foundation
import Network
import Darwin

enum NetworkUtils {
    static func localWiFiIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return nil
        }
        defer { freeifaddrs(ifaddr) }

        var preferredEn0: String?
        var fallbackIP: String?

        var ptr = firstAddr
        while true {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isRunning = (flags & IFF_RUNNING) == IFF_RUNNING
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" {
                        preferredEn0 = ip
                    } else if name.hasPrefix("en") || name.hasPrefix("bridge") {
                        if fallbackIP == nil { fallbackIP = ip }
                    } else if fallbackIP == nil && !ip.hasPrefix("169.254.") {
                        fallbackIP = ip
                    }
                }
            }

            guard let next = interface.ifa_next else { break }
            ptr = next
        }

        return preferredEn0 ?? fallbackIP
    }
}

final class LANHTTPServer {
    static let bonjourServiceType = "_htmlhub._tcp"

    private let queue = DispatchQueue(label: "com.htmlhub.lanserver", qos: .userInitiated)
    private var listener: NWListener?
    private var sseClients: [UUID: NWConnection] = [:]
    private let sseLock = NSLock()

    private(set) var isRunning: Bool = false
    private(set) var activePort: UInt16 = 8765

    var requestHandler: ((HTTPRequest) async -> HTTPResponse)?
    var onStateChanged: ((Bool, UInt16, String?) -> Void)?

    func start(port: UInt16, deviceId: String, deviceName: String, projectCount: Int) {
        stop()

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                onStateChanged?(false, port, "无效端口号: \(port)")
                return
            }

            let newListener = try NWListener(using: params, on: nwPort)
            newListener.service = makeBonjourService(
                deviceId: deviceId,
                deviceName: deviceName,
                port: port,
                projectCount: projectCount
            )

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    let boundPort = newListener.port?.rawValue ?? port
                    self.isRunning = true
                    self.activePort = boundPort
                    self.onStateChanged?(true, boundPort, nil)
                case .failed(let error):
                    self.isRunning = false
                    self.onStateChanged?(false, port, error.localizedDescription)
                case .cancelled:
                    self.isRunning = false
                    self.onStateChanged?(false, port, nil)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            self.listener = newListener
            self.activePort = port
            newListener.start(queue: queue)
        } catch {
            isRunning = false
            onStateChanged?(false, port, error.localizedDescription)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false

        sseLock.lock()
        let clients = Array(sseClients.values)
        sseClients.removeAll()
        sseLock.unlock()
        for conn in clients {
            conn.cancel()
        }
        onStateChanged?(false, activePort, nil)
    }

    func updateBonjourMetadata(deviceId: String, deviceName: String, projectCount: Int) {
        queue.async { [weak self] in
            guard let self = self, let listener = self.listener, self.isRunning else { return }
            listener.service = self.makeBonjourService(
                deviceId: deviceId,
                deviceName: deviceName,
                port: self.activePort,
                projectCount: projectCount
            )
        }
    }

    func broadcastSSE(event: String, jsonPayload: String) {
        let message = "event: \(event)\ndata: \(jsonPayload)\n\n"
        let payload = Data(message.utf8)

        sseLock.lock()
        let entries = Array(sseClients)
        sseLock.unlock()

        for (id, conn) in entries {
            conn.send(content: payload, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.removeSSEClient(id: id)
                    conn.cancel()
                }
            })
        }
    }

    // MARK: - Bonjour Helper

    private func makeBonjourService(
        deviceId: String,
        deviceName: String,
        port: UInt16,
        projectCount: Int
    ) -> NWListener.Service {
        let ip = NetworkUtils.localWiFiIPAddress() ?? ""
        var txt = NWTXTRecord()
        txt["v"] = "1"
        txt["id"] = deviceId
        txt["name"] = String(deviceName.prefix(40))
        txt["ip"] = ip
        txt["port"] = "\(port)"
        txt["count"] = "\(projectCount)"
        return NWListener.Service(
            name: deviceName,
            type: Self.bonjourServiceType,
            domain: nil,
            txtRecord: txt
        )
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let clientIP = extractClientIP(from: connection.endpoint)
        receiveLoop(connection: connection, buffer: Data(), clientIP: clientIP, sentContinue: false)
    }

    private func receiveLoop(connection: NWConnection, buffer: Data, clientIP: String, sentContinue: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            var updatedBuffer = buffer
            if let chunk = data, !chunk.isEmpty {
                updatedBuffer.append(chunk)
            }

            if updatedBuffer.isEmpty && isComplete {
                connection.cancel()
                return
            }

            let parseResult = HTTPParser.parse(
                buffer: updatedBuffer,
                clientIP: clientIP,
                alreadySentContinue: sentContinue
            )

            switch parseResult {
            case .incomplete(let needsContinue):
                if isComplete {
                    let resp = HTTPResponse.error(status: 400, message: "Incomplete HTTP request")
                    self.sendAndClose(connection: connection, response: resp)
                    return
                }
                if needsContinue {
                    let continueBytes = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                    connection.send(content: continueBytes, completion: .contentProcessed { [weak self] sendErr in
                        if sendErr != nil {
                            connection.cancel()
                        } else {
                            self?.receiveLoop(connection: connection, buffer: updatedBuffer, clientIP: clientIP, sentContinue: true)
                        }
                    })
                } else {
                    self.receiveLoop(connection: connection, buffer: updatedBuffer, clientIP: clientIP, sentContinue: sentContinue)
                }

            case .malformed(let reason):
                let resp = HTTPResponse.error(status: 400, message: reason)
                self.sendAndClose(connection: connection, response: resp)

            case .complete(let request):
                // Special-case SSE stream endpoint
                if request.method == "GET" && request.path == "/api/v1/events" {
                    self.upgradeToSSE(connection: connection)
                    return
                }

                guard let handler = self.requestHandler else {
                    self.sendAndClose(connection: connection, response: .error(status: 500, message: "Server handler not ready"))
                    return
                }

                Task {
                    let response = await handler(request)
                    self.sendAndClose(connection: connection, response: response)
                }
            }
        }
    }

    private func upgradeToSSE(connection: NWConnection) {
        let clientId = UUID()
        let headers = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache",
            "Connection: keep-alive",
            "Access-Control-Allow-Origin: *",
            "",
            "event: connected\ndata: {\"ok\":true}\n\n"
        ].joined(separator: "\r\n")

        sseLock.lock()
        sseClients[clientId] = connection
        sseLock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.removeSSEClient(id: clientId)
            default:
                break
            }
        }

        connection.send(content: Data(headers.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.removeSSEClient(id: clientId)
                connection.cancel()
            }
        })
    }

    private func removeSSEClient(id: UUID) {
        sseLock.lock()
        sseClients.removeValue(forKey: id)
        sseLock.unlock()
    }

    private func sendAndClose(connection: NWConnection, response: HTTPResponse) {
        let raw = response.serialize()
        connection.send(content: raw, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func extractClientIP(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            let raw = "\(host)"
            return String(raw.split(separator: "%").first ?? Substring(raw))
        default:
            return "unknown"
        }
    }
}
