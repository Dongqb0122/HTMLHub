import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var portInput: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("设备与网络") {
                    HStack {
                        Text("设备名称")
                        TextField("iPhone", text: $appState.settings.deviceName)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("监听端口")
                        TextField("8765", text: $portInput)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Button("应用端口与设备名并重启服务") {
                        applyNetworkSettings()
                    }
                    Toggle("打开 App 自动启动局域网服务", isOn: $appState.settings.autoStartServer)
                }

                Section("存储与数据") {
                    HStack {
                        Text("项目总数")
                        Spacer()
                        Text("\(appState.projects.count) 个")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("占用空间")
                        Spacer()
                        Text(ByteCountFormatterHelper.format(appState.store.totalStorageBytes()))
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("设备 ID")
                        Spacer()
                        Text(appState.deviceId)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Button("重新扫描文件 App 共享目录") {
                        appState.reloadProjectsFromDisk()
                        appState.showToast("已刷新本地 HTML 项目列表")
                    }
                }

                Section("支持的局域网 Agent 接口速览") {
                    apiRow("GET /api/v1/projects", "获取全部 HTML 软件与阅读列表")
                    apiRow("POST /api/v1/projects", "JSON / HTML / ZIP 创建或上传项目")
                    apiRow("GET /api/v1/projects/{id}/files/{path}", "读取任意文件内容")
                    apiRow("PUT /api/v1/projects/{id}/files/{path}", "覆盖写入文件并自动热重载")
                    apiRow("PATCH /api/v1/projects/{id}/files/{path}", "搜索替换补丁修改（Agent 首选）")
                    apiRow("POST /api/v1/projects/{id}/batch", "一次批量写入/删除多个文件")
                    apiRow("POST /api/v1/projects/{id}/upload-zip", "ZIP 打包上传解压")
                    apiRow("POST /api/v1/projects/{id}/open", "远程在手机屏幕上打开项目")
                    apiRow("GET /api/v1/runtime/console", "拉取手机 WebView 控制台日志与报错")
                    apiRow("GET /api/v1/sync/manifest", "增量同步文件 SHA-256 清单")
                }

                Section("关于 HTMLHub") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.0.0")
                            .foregroundColor(.secondary)
                    }
                    Text("通过系统“文件”App -> 我的 iPhone -> HTMLHub -> Projects，也可直接拷贝多文件 HTML 项目。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
            .onAppear {
                portInput = "\(appState.settings.port)"
            }
        }
    }

    private func applyNetworkSettings() {
        if let parsed = UInt16(portInput), parsed >= 1024 {
            appState.settings.port = parsed
            appState.restartServer()
            appState.showToast("局域网服务已重启在端口 \(parsed)")
        } else {
            appState.showToast("端口号请输入 1024 ~ 65535 之间的数字")
        }
    }

    private func apiRow(_ endpoint: String, _ desc: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(endpoint)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
            Text(desc)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}
