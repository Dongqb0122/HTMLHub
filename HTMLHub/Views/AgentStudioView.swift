import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

struct AgentStudioView: View {
    @EnvironmentObject var appState: AppState
    @State private var showQRCode: Bool = false

    var body: some View {
        NavigationStack {
            List {
                // Server Hero Card
                Section("局域网 HTTP & Agent 服务") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(appState.isServerRunning ? Color.green : Color.red)
                                    .frame(width: 10, height: 10)
                                Text(appState.isServerRunning ? "服务运行中" : "服务已停止")
                                    .font(.headline)
                            }
                            Text(appState.lanBaseURL)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(.accentColor)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button(appState.isServerRunning ? "停止" : "启动") {
                            if appState.isServerRunning {
                                appState.stopServer()
                            } else {
                                appState.startServer()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(appState.isServerRunning ? .red : .green)
                    }

                    if let err = appState.serverError {
                        Text("错误: \(err)")
                            .font(.caption)
                            .foregroundColor(.red)
                    }

                    HStack {
                        Button {
                            UIPasteboard.general.string = appState.lanBaseURL
                            appState.showToast("已复制局域网 Web 工作台地址")
                        } label: {
                            Label("复制地址", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showQRCode.toggle()
                        } label: {
                            Label(showQRCode ? "隐藏二维码" : "扫码打开工作台", systemImage: "qrcode")
                        }
                        .buttonStyle(.bordered)
                    }

                    if showQRCode, let qr = generateQRCode(from: appState.lanBaseURL) {
                        VStack(spacing: 8) {
                            Image(uiImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 180, height: 180)
                            Text("电脑或另一台设备浏览器打开 \(appState.lanBaseURL) 即可在线拖拽上传与编辑代码")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                }

                // Token & One-Tap Agent Prompt
                Section("AI Agent 接入凭证") {
                    Toggle("启用局域网 Token 鉴权", isOn: $appState.settings.requireAuth)

                    if appState.settings.requireAuth {
                        HStack {
                            Text("API Token")
                            Spacer()
                            Text(appState.settings.apiToken)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }

                        HStack {
                            Button {
                                UIPasteboard.general.string = appState.settings.apiToken
                                appState.showToast("已复制 Token")
                            } label: {
                                Label("复制 Token", systemImage: "key.fill")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                appState.settings.apiToken = ServerSettings.generateToken()
                                appState.showToast("已重新生成 Token")
                            } label: {
                                Label("重置 Token", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Button {
                        UIPasteboard.general.string = appState.buildAgentPromptForCopy()
                        appState.showToast("已复制 AI Agent 完整接入提示词")
                    } label: {
                        HStack {
                            Image(systemName: "sparkles")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一键复制 AI Agent 接入指令")
                                    .font(.subheadline.weight(.semibold))
                                Text("直接粘贴给 Claude Code / Cursor / Codex / Antigravity 即可在线修改手机 HTML")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                // Agent Permissions & Live Reload
                Section("在线协作权限") {
                    Toggle("允许局域网 Agent 在线修改/上传", isOn: $appState.settings.allowRemoteEdit)
                    Toggle("文件修改后自动热重载当前页面", isOn: $appState.settings.autoReloadOnChange)
                    Toggle("允许远程 JS 调试求值 (/runtime/eval)", isOn: $appState.settings.allowRemoteJSEval)
                    Toggle("服务运行时保持屏幕常亮", isOn: $appState.settings.keepScreenAwakeWhenServing)
                        .onChange(of: appState.settings.keepScreenAwakeWhenServing) { _ in
                            appState.updateIdleTimer()
                        }
                }

                // Live Agent Activity Log
                Section {
                    if appState.agentActivities.isEmpty {
                        Text("等待同局域网 Agent 或桌面 Web 工作台发起请求...")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(appState.agentActivities.prefix(30)) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.method)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(methodColor(item.method).opacity(0.18))
                                        .foregroundColor(methodColor(item.method))
                                        .clipShape(Capsule())

                                    Text("\(item.statusCode)")
                                        .font(.caption2.bold())
                                        .foregroundColor(item.statusCode < 400 ? .green : .red)

                                    Text(item.clientIP)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.secondary)

                                    Spacer()

                                    Text(item.timestamp, style: .time)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(item.path)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(2)
                                Text(item.summary)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    HStack {
                        Text("局域网 Agent 实时操作日志")
                        Spacer()
                        if !appState.agentActivities.isEmpty {
                            Button("清空") {
                                appState.agentActivities.removeAll()
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("Agent 在线")
            .refreshable {
                appState.refreshLocalIP()
            }
        }
    }

    private func methodColor(_ method: String) -> Color {
        switch method {
        case "GET": return .blue
        case "POST": return .green
        case "PUT": return .orange
        case "PATCH": return .purple
        case "DELETE": return .red
        default: return .secondary
        }
    }

    private func generateQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
