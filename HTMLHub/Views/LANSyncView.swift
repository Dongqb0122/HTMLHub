import SwiftUI

struct LANSyncView: View {
    @EnvironmentObject var appState: AppState

    @State private var manualName: String = ""
    @State private var manualHost: String = ""
    @State private var manualPort: String = "8765"
    @State private var peerTokens: [String: String] = [:]

    @State private var selectedPeerForSync: LANPeer?
    @State private var showAddPeerSheet: Bool = false

    var body: some View {
        LANSyncContentView(
            discovery: appState.discovery,
            manualName: $manualName,
            manualHost: $manualHost,
            manualPort: $manualPort,
            peerTokens: $peerTokens,
            selectedPeerForSync: $selectedPeerForSync,
            showAddPeerSheet: $showAddPeerSheet
        )
    }
}

private struct LANSyncContentView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var discovery: BonjourDiscovery

    @Binding var manualName: String
    @Binding var manualHost: String
    @Binding var manualPort: String
    @Binding var peerTokens: [String: String]
    @Binding var selectedPeerForSync: LANPeer?
    @Binding var showAddPeerSheet: Bool

    var body: some View {
        NavigationStack {
            List {
                Section("本机局域网广播状态") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(appState.settings.deviceName)
                                .font(.headline)
                            Text(appState.isServerRunning ? appState.lanBaseURL : "服务未运行，其他设备无法发现本机")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(appState.isServerRunning ? "重启广播" : "开启服务") {
                            appState.restartServer()
                            discovery.start(ownDeviceId: appState.deviceId)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Section {
                    if discovery.discoveredPeers.isEmpty {
                        HStack(spacing: 10) {
                            if discovery.isScanning {
                                ProgressView()
                            } else {
                                Image(systemName: "wifi.exclamationmark")
                                    .foregroundColor(.orange)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("正在同一局域网搜索其他 HTMLHub 设备...")
                                    .font(.subheadline)
                                Text("确保两台设备连接同一 Wi-Fi 且均已打开 HTMLHub")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(discovery.discoveredPeers) { peer in
                            peerRow(peer)
                        }
                    }
                } header: {
                    HStack {
                        Text("自动发现的局域网设备 (Bonjour)")
                        Spacer()
                        Button("重新扫描") {
                            discovery.start(ownDeviceId: appState.deviceId)
                        }
                        .font(.caption)
                    }
                }

                Section {
                    if appState.manualPeers.isEmpty {
                        Text("可手动添加同一局域网下的 iPhone / iPad 或电脑同步服务地址（例如 192.168.1.25:8765）。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(appState.manualPeers) { peer in
                            peerRow(peer)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        appState.removeManualPeer(peer)
                                    } label: {
                                        Label("移除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                } header: {
                    HStack {
                        Text("手动添加的局域网节点")
                        Spacer()
                        Button("+ 添加地址") {
                            showAddPeerSheet = true
                        }
                        .font(.caption)
                    }
                }

                Section("电脑文件夹同步说明") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("使用仓库内置的 Python 零依赖同步脚本，可在电脑与本机之间双向同步整个 HTML 文件夹，或监听本地修改实时推送：")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Text("python tools/htmlhub_cli.py --url \(appState.lanBaseURL) --token \(appState.settings.apiToken) sync --dir ./my-html-apps")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .background(Color(.tertiarySystemBackground))
                            .cornerRadius(8)
                    }
                }
            }
            .navigationTitle("局域网同步")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showAddPeerSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddPeerSheet) {
                addManualPeerSheet
            }
            .sheet(item: $selectedPeerForSync) { peer in
                PeerSyncSheet(
                    peer: peer,
                    token: Binding(
                        get: { peerTokens[peer.id] ?? "" },
                        set: { peerTokens[peer.id] = $0 }
                    )
                )
                .environmentObject(appState)
            }
        }
    }

    private func peerRow(_ peer: LANPeer) -> some View {
        Button {
            selectedPeerForSync = peer
        } label: {
            HStack(spacing: 12) {
                Image(systemName: peer.isManual ? "network" : "iphone.radiowaves.left.and.right")
                    .font(.title3)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(peer.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(peer.baseURLString)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Spacer()
                if peer.projectCount > 0 {
                    Text("\(peer.projectCount) 项")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var addManualPeerSheet: some View {
        NavigationStack {
            Form {
                Section("对端设备信息") {
                    TextField("备注名称（可选，如 iPad）", text: $manualName)
                    TextField("局域网 IP（如 192.168.1.18）", text: $manualHost)
                        .keyboardType(.URL)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                    TextField("端口（默认 8765）", text: $manualPort)
                        .keyboardType(.numberPad)
                }
            }
            .navigationTitle("添加局域网设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddPeerSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let p = Int(manualPort) ?? 8765
                        appState.addManualPeer(name: manualName, host: manualHost, port: p)
                        manualName = ""
                        manualHost = ""
                        manualPort = "8765"
                        showAddPeerSheet = false
                    }
                    .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct PeerSyncSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let peer: LANPeer
    @Binding var token: String

    @State private var diffs: [ProjectSyncDiff] = []
    @State private var remoteDeviceName: String = ""
    @State private var isLoading: Bool = false
    @State private var statusText: String = "点击“检查差异”比对两台设备的 HTML 项目"
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                Section("目标设备") {
                    HStack {
                        Text("地址")
                        Spacer()
                        Text(peer.baseURLString)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    SecureField("对端 Token（若对端开启鉴权则填写）", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    Button {
                        Task { await loadDiff() }
                    } label: {
                        HStack {
                            Image(systemName: "magnifyingglass.circle.fill")
                            Text("连接并比对项目差异")
                        }
                    }
                    .disabled(isLoading)
                }

                Section("一键同步操作") {
                    Button {
                        Task { await runBidirectionalSync() }
                    } label: {
                        Label("智能双向同步（按最新修改时间合并）", systemImage: "arrow.left.arrow.right.circle.fill")
                    }
                    .disabled(isLoading)

                    Button {
                        Task { await runPushAll() }
                    } label: {
                        Label("全部推送到对端", systemImage: "arrow.up.circle")
                    }
                    .disabled(isLoading)

                    Button {
                        Task { await runPullAll() }
                    } label: {
                        Label("从对端全部拉取到本机", systemImage: "arrow.down.circle")
                    }
                    .disabled(isLoading)
                }

                Section("状态") {
                    if isLoading {
                        HStack {
                            ProgressView()
                            Text(statusText)
                                .font(.footnote)
                        }
                    } else {
                        Text(statusText)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if let err = errorText {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                if !diffs.isEmpty {
                    Section("差异预览 (\(diffs.count) 个项目)") {
                        ForEach(diffs) { diff in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(diff.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text(diff.summary)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(diff.action.displayName)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(badgeColor(diff.action).opacity(0.16))
                                    .foregroundColor(badgeColor(diff.action))
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
            }
            .navigationTitle(remoteDeviceName.isEmpty ? peer.name : remoteDeviceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await loadDiff()
            }
        }
    }

    private func loadDiff() async {
        isLoading = true
        errorText = nil
        statusText = "正在获取对端清单..."
        do {
            let local = appState.store.buildManifest(deviceId: appState.deviceId, deviceName: appState.settings.deviceName)
            let remote = try await appState.syncEngine.fetchRemoteManifest(baseURL: peer.baseURLString, token: token.isEmpty ? nil : token)
            remoteDeviceName = remote.deviceName
            diffs = appState.syncEngine.computeDiff(local: local, remote: remote)
            statusText = "已连接 \(remote.deviceName)，共检测到 \(diffs.count) 个项目"
        } catch {
            errorText = error.localizedDescription
            statusText = "连接失败，请确认对端地址与 Token"
        }
        isLoading = false
    }

    private func runBidirectionalSync() async {
        isLoading = true
        errorText = nil
        statusText = "正在执行增量双向同步..."
        do {
            let summary = try await appState.syncEngine.syncBidirectional(
                peerBaseURL: peer.baseURLString,
                token: token.isEmpty ? nil : token,
                deviceId: appState.deviceId,
                deviceName: appState.settings.deviceName,
                store: appState.store
            )
            appState.reloadProjectsFromDisk()
            statusText = "双向同步完成：推送 \(summary.pushedProjects) 项，拉取 \(summary.pulledProjects) 项，传输 \(summary.transferredFiles) 个文件"
            if !summary.errors.isEmpty {
                errorText = summary.errors.joined(separator: "\n")
            }
            await loadDiff()
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }

    private func runPushAll() async {
        isLoading = true
        errorText = nil
        statusText = "正在推送所有项目..."
        do {
            let summary = try await appState.syncEngine.pushAll(
                peerBaseURL: peer.baseURLString,
                token: token.isEmpty ? nil : token,
                deviceId: appState.deviceId,
                deviceName: appState.settings.deviceName,
                store: appState.store
            )
            statusText = "推送完成：\(summary.pushedProjects) 个项目，\(summary.transferredFiles) 个文件"
            if !summary.errors.isEmpty { errorText = summary.errors.joined(separator: "\n") }
            await loadDiff()
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }

    private func runPullAll() async {
        isLoading = true
        errorText = nil
        statusText = "正在拉取对端项目..."
        do {
            let summary = try await appState.syncEngine.pullAll(
                peerBaseURL: peer.baseURLString,
                token: token.isEmpty ? nil : token,
                store: appState.store
            )
            appState.reloadProjectsFromDisk()
            statusText = "拉取完成：\(summary.pulledProjects) 个项目，\(summary.transferredFiles) 个文件"
            if !summary.errors.isEmpty { errorText = summary.errors.joined(separator: "\n") }
            await loadDiff()
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }

    private func badgeColor(_ action: SyncActionType) -> Color {
        switch action {
        case .pushNew, .pushUpdate: return .blue
        case .pullNew, .pullUpdate: return .purple
        case .upToDate: return .green
        }
    }
}
