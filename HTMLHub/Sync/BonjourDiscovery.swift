import Foundation
import Network

@MainActor
final class BonjourDiscovery: ObservableObject {
    @Published var discoveredPeers: [LANPeer] = []
    @Published var isScanning: Bool = false
    @Published var lastError: String?

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.htmlhub.bonjour.browser")
    private var ownDeviceId: String = ""

    func start(ownDeviceId: String) {
        self.ownDeviceId = ownDeviceId
        stop()

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: LANHTTPServer.bonjourServiceType,
            domain: nil
        )
        let params = NWParameters.tcp
        params.includePeerToPeer = true

        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                    self.lastError = nil
                case .failed(let error):
                    self.isScanning = false
                    self.lastError = error.localizedDescription
                case .cancelled:
                    self.isScanning = false
                default:
                    break
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self else { return }
            let now = Date()
            var parsed: [LANPeer] = []

            for result in results {
                var name = "HTMLHub 设备"
                if case .service(let svcName, _, _, _) = result.endpoint {
                    name = svcName
                }

                if case .bonjour(let txt) = result.metadata {
                    let peerId = txt["id"] ?? ""
                    let ip = txt["ip"] ?? ""
                    let port = Int(txt["port"] ?? "8765") ?? 8765
                    let txtName = txt["name"] ?? name
                    let count = Int(txt["count"] ?? "0") ?? 0

                    if !peerId.isEmpty && peerId == self.ownDeviceId {
                        continue
                    }
                    guard !ip.isEmpty else { continue }

                    parsed.append(
                        LANPeer(
                            id: peerId.isEmpty ? "\(ip):\(port)" : peerId,
                            name: txtName,
                            host: ip,
                            port: port,
                            projectCount: count,
                            isManual: false,
                            lastSeen: now
                        )
                    )
                }
            }

            Task { @MainActor [weak self] in
                self?.discoveredPeers = parsed.sorted { $0.name < $1.name }
            }
        }

        self.browser = newBrowser
        newBrowser.start(queue: queue)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        isScanning = false
    }
}
