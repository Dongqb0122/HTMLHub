import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var appState: AppState

    enum FilterOption: String, CaseIterable, Identifiable {
        case all = "全部"
        case app = "HTML 软件"
        case reader = "HTML 阅读"
        case favorite = "收藏"
        var id: String { rawValue }
    }

    @State private var filter: FilterOption = .all
    @State private var searchText: String = ""
    @State private var showFileImporter: Bool = false
    @State private var showCreateSheet: Bool = false
    @State private var inspectingProject: HTMLProject?

    private var filteredProjects: [HTMLProject] {
        appState.projects.filter { project in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .app: matchesFilter = project.mode == .app
            case .reader: matchesFilter = project.mode == .reader
            case .favorite: matchesFilter = project.isFavorite
            }
            guard matchesFilter else { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return project.name.lowercased().contains(q)
                || project.id.lowercased().contains(q)
                || project.description.lowercased().contains(q)
                || project.tags.contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Status Strip
                statusStrip

                // Filter Pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(FilterOption.allCases) { option in
                            Button {
                                filter = option
                            } label: {
                                Text(option.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(filter == option ? Color.accentColor : Color(.secondarySystemBackground))
                                    .foregroundColor(filter == option ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if filteredProjects.isEmpty {
                    emptyStateView
                } else {
                    List {
                        ForEach(filteredProjects) { project in
                            projectRow(project)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    appState.openProject(project)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        appState.deleteProject(project)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button {
                                        inspectingProject = project
                                    } label: {
                                        Label("文件/编辑", systemImage: "folder")
                                    }
                                    .tint(.indigo)
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        appState.toggleFavorite(project)
                                    } label: {
                                        Label(project.isFavorite ? "取消收藏" : "收藏", systemImage: project.isFavorite ? "star.slash" : "star.fill")
                                    }
                                    .tint(.orange)
                                }
                                .contextMenu {
                                    Button {
                                        appState.openProject(project)
                                    } label: {
                                        Label("打开运行 / 阅读", systemImage: "play.fill")
                                    }
                                    Button {
                                        inspectingProject = project
                                    } label: {
                                        Label("查看文件与代码编辑", systemImage: "doc.text.magnifyingglass")
                                    }
                                    Button {
                                        appState.toggleFavorite(project)
                                    } label: {
                                        Label(project.isFavorite ? "取消收藏" : "加入收藏", systemImage: project.isFavorite ? "star.slash" : "star")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        appState.deleteProject(project)
                                    } label: {
                                        Label("删除项目", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        appState.reloadProjectsFromDisk()
                    }
                }
            }
            .navigationTitle("HTMLHub")
            .searchable(text: $searchText, prompt: "搜索 HTML 软件、文档或标签")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("导入 HTML / ZIP 文件", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showCreateSheet = true
                        } label: {
                            Label("新建 / 粘贴 HTML 代码", systemImage: "plus.square.on.square")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.html, .zip],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        appState.importIncomingFileURL(url)
                    }
                case .failure(let error):
                    appState.showToast("选择文件失败: \(error.localizedDescription)")
                }
            }
            .sheet(isPresented: $showCreateSheet) {
                ImportProjectSheet()
                    .environmentObject(appState)
            }
            .sheet(item: $inspectingProject) { project in
                ProjectDetailSheet(project: project)
                    .environmentObject(appState)
            }
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(appState.isServerRunning ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(appState.isServerRunning ? "局域网服务在线 · \(appState.lanBaseURL)" : "局域网服务已暂停")
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            Text("\(appState.projects.count) 项")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground).opacity(0.6))
    }

    private func projectRow(_ project: HTMLProject) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(project.mode == .app ? Color.blue.opacity(0.14) : Color.purple.opacity(0.14))
                    .frame(width: 46, height: 46)
                Image(systemName: project.mode.iconName)
                    .font(.title3)
                    .foregroundColor(project.mode == .app ? .blue : .purple)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(project.name)
                        .font(.headline)
                        .lineLimit(1)
                    if project.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }

                if !project.description.isEmpty {
                    Text(project.description)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Text(project.mode.shortLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(project.mode == .app ? Color.blue.opacity(0.15) : Color.purple.opacity(0.15))
                        .foregroundColor(project.mode == .app ? .blue : .purple)
                        .clipShape(Capsule())

                    Text("\(project.fileCount) 文件 · \(ByteCountFormatterHelper.format(project.totalBytes))")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    if project.mode == .reader && project.readingProgress > 0.01 {
                        Text("已读 \(Int(project.readingProgress * 100))%")
                            .font(.caption2)
                            .foregroundColor(.purple)
                    }
                }
            }

            Spacer()

            Button {
                inspectingProject = project
            } label: {
                Image(systemName: "info.circle")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "doc.richtext")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text("暂无匹配的 HTML 项目")
                .font(.headline)
            Text("点击右上角 + 导入 .html / .zip 文件，或在「Agent 在线」让电脑 AI Agent 直接上传。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 12) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入文件", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showCreateSheet = true
                } label: {
                    Label("新建/粘贴", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
    }
}
