import SwiftUI
import UIKit

struct ImportProjectSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var mode: ProjectMode = .app
    @State private var descriptionText: String = ""
    @State private var customHTML: String = ""
    @State private var useCustomHTML: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("项目名称（如：待办清单 / 读书笔记）", text: $name)
                    Picker("使用场景", selection: $mode) {
                        ForEach(ProjectMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    TextField("简短说明（可选）", text: $descriptionText)
                }

                Section {
                    Toggle("直接粘贴 HTML 源码", isOn: $useCustomHTML)
                    if useCustomHTML {
                        HStack {
                            Text("HTML 代码")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("从剪贴板粘贴") {
                                if let pasted = UIPasteboard.general.string {
                                    customHTML = pasted
                                }
                            }
                            .font(.caption)
                        }
                        TextEditor(text: $customHTML)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 200)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                    } else {
                        Text(mode == .app
                             ? "将自动生成带 LocalStorage 交互示例的空白 HTML5 软件模板。"
                             : "将自动生成适合移动端长文阅读的 HTML 阅读文档模板。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    }
                } header: {
                    Text("内容来源")
                }
            }
            .navigationTitle("新建 HTML 项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        createProject()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !useCustomHTML)
                }
            }
        }
    }

    private func createProject() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? (mode == .app ? "新建 HTML 软件" : "新建 HTML 文档") : trimmedName
        var files: [String: Data] = [:]
        if useCustomHTML && !customHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            files["index.html"] = Data(customHTML.utf8)
        }
        do {
            let created = try appState.store.createProject(
                name: finalName,
                mode: mode,
                description: descriptionText,
                entryFile: "index.html",
                initialFiles: files
            )
            appState.reloadProjectsFromDisk()
            appState.showToast("已创建: \(created.name)")
            dismiss()
        } catch {
            appState.showToast("创建失败: \(error.localizedDescription)")
        }
    }
}
