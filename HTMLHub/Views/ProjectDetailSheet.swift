import SwiftUI
import UIKit

struct ProjectDetailSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let project: HTMLProject

    @State private var name: String
    @State private var descriptionText: String
    @State private var mode: ProjectMode
    @State private var entryFile: String
    @State private var files: [ProjectFileNode] = []
    @State private var editingFile: ProjectFileNode?
    @State private var showNewFileAlert: Bool = false
    @State private var newFilePath: String = ""
    @State private var shareZipURL: URL?

    init(project: HTMLProject) {
        self.project = project
        _name = State(initialValue: project.name)
        _descriptionText = State(initialValue: project.description)
        _mode = State(initialValue: project.mode)
        _entryFile = State(initialValue: project.entryFile)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("项目信息") {
                    TextField("项目名称", text: $name)
                    TextField("简介描述", text: $descriptionText)
                    Picker("运行模式", selection: $mode) {
                        ForEach(ProjectMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    HStack {
                        Text("入口文件")
                        Spacer()
                        TextField("index.html", text: $entryFile)
                            .multilineTextAlignment(.trailing)
                            .font(.system(.subheadline, design: .monospaced))
                    }
                    HStack {
                        Text("项目 ID")
                        Spacer()
                        Text(project.id)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Button("保存信息修改") {
                        saveMetadata()
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }

                Section {
                    ForEach(files) { file in
                        Button {
                            if file.isText {
                                editingFile = file
                            } else {
                                appState.showToast("二进制文件不支持直接文本编辑")
                            }
                        } label: {
                            HStack {
                                Image(systemName: file.isText ? "doc.text" : "doc.fill")
                                    .foregroundColor(file.isText ? .accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.relativePath)
                                        .font(.system(.subheadline, design: .monospaced))
                                        .foregroundColor(.primary)
                                    Text("\(ByteCountFormatterHelper.format(file.size)) · \(file.sha256.prefix(8))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if file.isText {
                                    Image(systemName: "pencil")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                deleteFile(file)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("文件列表 (\(files.count))")
                        Spacer()
                        Button("+ 新建文件") {
                            newFilePath = ""
                            showNewFileAlert = true
                        }
                        .font(.caption)
                    }
                }

                Section("快捷操作") {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            appState.openProject(project)
                        }
                    } label: {
                        Label("立即运行 / 阅读", systemImage: "play.circle.fill")
                    }

                    Button {
                        exportZip()
                    } label: {
                        Label("导出为 ZIP 压缩包", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        let url = "\(appState.lanBaseURL)/apps/\(project.id)/"
                        UIPasteboard.general.string = url
                        appState.showToast("已复制局域网访问链接")
                    } label: {
                        Label("复制局域网浏览器访问链接", systemImage: "link")
                    }
                }
            }
            .navigationTitle("项目管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { loadFiles() }
            .alert("新建文件", isPresented: $showNewFileAlert) {
                TextField("相对路径 (如 style.css)", text: $newFilePath)
                Button("取消", role: .cancel) {}
                Button("创建") { createNewFile() }
            }
            .sheet(item: $editingFile) { file in
                FileCodeEditorSheet(projectId: project.id, file: file) {
                    loadFiles()
                    appState.reloadProjectsFromDisk()
                }
                .environmentObject(appState)
            }
            .sheet(isPresented: Binding(
                get: { shareZipURL != nil },
                set: { if !$0 { shareZipURL = nil } }
            )) {
                if let url = shareZipURL {
                    ActivityShareSheet(items: [url])
                }
            }
        }
    }

    private func loadFiles() {
        files = (try? appState.store.listFiles(projectId: project.id)) ?? []
    }

    private func saveMetadata() {
        do {
            _ = try appState.store.updateProjectMetadata(
                id: project.id,
                name: name,
                mode: mode,
                description: descriptionText,
                entryFile: entryFile
            )
            appState.reloadProjectsFromDisk()
            appState.showToast("项目信息已更新")
        } catch {
            appState.showToast("保存失败: \(error.localizedDescription)")
        }
    }

    private func createNewFile() {
        let trimmed = newFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try appState.store.writeFile(projectId: project.id, relativePath: trimmed, data: Data())
            loadFiles()
            appState.reloadProjectsFromDisk()
            if let created = files.first(where: { $0.relativePath == trimmed }) {
                editingFile = created
            }
        } catch {
            appState.showToast("创建失败: \(error.localizedDescription)")
        }
    }

    private func deleteFile(_ file: ProjectFileNode) {
        do {
            _ = try appState.store.deleteFile(projectId: project.id, relativePath: file.relativePath)
            loadFiles()
            appState.reloadProjectsFromDisk()
        } catch {
            appState.showToast("删除失败: \(error.localizedDescription)")
        }
    }

    private func exportZip() {
        do {
            let zipData = try appState.store.exportZip(projectId: project.id)
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(project.id).zip")
            try zipData.write(to: tmpURL, options: .atomic)
            shareZipURL = tmpURL
        } catch {
            appState.showToast("导出失败: \(error.localizedDescription)")
        }
    }
}

struct FileCodeEditorSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let projectId: String
    let file: ProjectFileNode
    let onSaved: () -> Void

    @State private var code: String = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $code)
                .font(.system(.footnote, design: .monospaced))
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .padding(8)
                .navigationTitle(file.relativePath)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            save()
                        }
                    }
                }
                .onAppear {
                    if let data = try? appState.store.readFile(projectId: projectId, relativePath: file.relativePath),
                       let text = String(data: data, encoding: .utf8) {
                        code = text
                    }
                }
        }
    }

    private func save() {
        do {
            _ = try appState.store.writeFile(projectId: projectId, relativePath: file.relativePath, data: Data(code.utf8))
            onSaved()
            appState.showToast("已保存 \(file.relativePath)")
            dismiss()
        } catch {
            appState.showToast("保存失败: \(error.localizedDescription)")
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
