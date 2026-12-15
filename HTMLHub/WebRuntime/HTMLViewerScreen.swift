import SwiftUI

struct HTMLViewerScreen: View {
    @EnvironmentObject var appState: AppState
    let project: HTMLProject

    @StateObject private var controller = WebViewBridgeController()
    @State private var showControlsBar: Bool = true
    @State private var expandAppPill: Bool = false
    @State private var showReaderSettings: Bool = false
    @State private var showTOCSheet: Bool = false
    @State private var showConsoleSheet: Bool = false
    @State private var showSearchBar: Bool = false
    @State private var searchQuery: String = ""
    @State private var localReaderPrefs: ReaderPreferences

    init(project: HTMLProject) {
        self.project = project
        _localReaderPrefs = State(initialValue: project.readerPreferences)
    }

    private var currentProject: HTMLProject {
        appState.projects.first(where: { $0.id == project.id }) ?? project
    }

    private var targetURL: URL {
        URL(string: "\(appState.localAppLoopbackBaseURL)/apps/\(currentProject.id)/")
            ?? URL(string: "about:blank")!
    }

    private var errorLogCount: Int {
        appState.consoleLogs.filter { $0.projectId == currentProject.id && $0.level == "error" }.count
    }

    var body: some View {
        ZStack {
            HTMLWebView(
                url: targetURL,
                project: currentProject,
                reloadSignal: appState.reloadSignal,
                controller: controller,
                onConsoleLog: { level, msg in
                    appState.appendConsoleLog(projectId: currentProject.id, level: level, message: msg)
                },
                onScrollProgress: { ratio in
                    if currentProject.mode == .reader {
                        appState.updateReadingProgress(projectId: currentProject.id, progress: ratio)
                    }
                }
            )
            .ignoresSafeArea(edges: currentProject.mode == .app ? .bottom : [])

            // Live Reload Toast Banner from LAN Agent
            if let banner = appState.reloadBannerMessage {
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .foregroundColor(.cyan)
                        Text(banner)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82))
                    .clipShape(Capsule())
                    .padding(.top, 10)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if currentProject.mode == .app {
                appModeOverlay
            } else {
                readerModeOverlay
            }
        }
        .onAppear {
            appState.webViewEvaluator = { [weak controller] script in
                guard let controller = controller else {
                    throw ProjectStoreError.ioError("WebView 已关闭")
                }
                return try await controller.evaluateJavaScriptAsync(script)
            }
            localReaderPrefs = currentProject.readerPreferences
        }
        .onDisappear {
            appState.webViewEvaluator = nil
        }
        .sheet(isPresented: $showReaderSettings) {
            readerSettingsSheet
        }
        .sheet(isPresented: $showTOCSheet) {
            tocSheet
        }
        .sheet(isPresented: $showConsoleSheet) {
            consoleSheet
        }
    }

    // MARK: - App Mode Floating Pill

    private var appModeOverlay: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if expandAppPill {
                    HStack(spacing: 14) {
                        Button {
                            appState.closeActiveProject()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        if controller.canGoBack {
                            Button { controller.goBack() } label: {
                                Image(systemName: "chevron.left")
                            }
                        }
                        Button { controller.reload() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        Button { showConsoleSheet = true } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "terminal")
                                if errorLogCount > 0 {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 8, height: 8)
                                        .offset(x: 4, y: -4)
                                }
                            }
                        }
                        Button {
                            switchProjectMode()
                        } label: {
                            Image(systemName: "book.pages")
                        }
                        Button {
                            withAnimation(.spring(response: 0.28)) { expandAppPill = false }
                        } label: {
                            Image(systemName: "chevron.right.circle.fill")
                        }
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(.ultraThinMaterial)
                    .background(Color.black.opacity(0.62))
                    .clipShape(Capsule())
                    .shadow(radius: 8)
                } else {
                    Button {
                        withAnimation(.spring(response: 0.28)) { expandAppPill = true }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.system(size: 24))
                                .foregroundColor(.white)
                                .padding(10)
                                .background(Color.black.opacity(0.52))
                                .clipShape(Circle())
                            if errorLogCount > 0 {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 10, height: 10)
                            }
                        }
                    }
                }
            }
            .padding(.trailing, 16)
            .padding(.bottom, 18)
        }
    }

    // MARK: - Reader Mode Overlay

    private var readerModeOverlay: some View {
        VStack(spacing: 0) {
            if showControlsBar {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        Button {
                            appState.closeActiveProject()
                        } label: {
                            Image(systemName: "chevron.down.circle.fill")
                                .font(.title3)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(currentProject.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("阅读进度 \(Int(currentProject.readingProgress * 100))%")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button { showSearchBar.toggle() } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        Button {
                            controller.refreshTOC()
                            showTOCSheet = true
                        } label: {
                            Image(systemName: "list.bullet.indent")
                        }
                        Button { showReaderSettings = true } label: {
                            Image(systemName: "textformat.size")
                        }
                        Button { controller.reload() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    if showSearchBar {
                        HStack {
                            TextField("页内搜索关键词...", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { controller.findInPage(searchQuery) }
                            Button("查找") {
                                controller.findInPage(searchQuery)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }
                }
                .background(.ultraThinMaterial)
                .overlay(alignment: .bottom) { Divider() }
            }

            Spacer()

            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControlsBar.toggle()
                    }
                } label: {
                    Label(showControlsBar ? "沉浸阅读" : "显示工具栏", systemImage: showControlsBar ? "eye.slash" : "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .shadow(radius: 4)
                }

                Spacer()

                if showControlsBar {
                    Button {
                        showConsoleSheet = true
                    } label: {
                        Image(systemName: "terminal")
                            .font(.caption.weight(.semibold))
                            .padding(9)
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                    }

                    Button {
                        switchProjectMode()
                    } label: {
                        Label("切至软件模式", systemImage: "app.dashed")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Sheets

    private var readerSettingsSheet: some View {
        NavigationStack {
            Form {
                Section("外观主题") {
                    Picker("主题", selection: $localReaderPrefs.theme) {
                        ForEach(ReaderTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("排版缩放") {
                    VStack(alignment: .leading) {
                        Text("字号比例: \(Int(localReaderPrefs.fontScale * 100))%")
                        Slider(value: $localReaderPrefs.fontScale, in: 0.75...2.0, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("行距: \(String(format: "%.2f", localReaderPrefs.lineHeight))")
                        Slider(value: $localReaderPrefs.lineHeight, in: 1.2...2.4, step: 0.05)
                    }
                }
                Section("阅读体验") {
                    Toggle("阅读时保持屏幕常亮", isOn: $localReaderPrefs.keepAwake)
                }
            }
            .navigationTitle("阅读排版设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showReaderSettings = false }
                }
            }
            .onChange(of: localReaderPrefs) { updated in
                appState.updateReaderPreferences(projectId: currentProject.id, prefs: updated)
                controller.applyReaderPreferences(updated, enabled: true)
            }
        }
        .presentationDetents([.medium])
    }

    private var tocSheet: some View {
        NavigationStack {
            Group {
                if controller.tocItems.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("未在当前 HTML 中检测到 H1-H4 标题")
                            .foregroundColor(.secondary)
                    }
                } else {
                    List(controller.tocItems) { item in
                        Button {
                            controller.scrollToHeading(item.elementId)
                            showTOCSheet = false
                        } label: {
                            HStack {
                                Text(item.text)
                                    .font(item.level <= 2 ? .body.weight(.semibold) : .subheadline)
                                    .padding(.leading, CGFloat(max(0, item.level - 1) * 14))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("文档目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showTOCSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var consoleSheet: some View {
        NavigationStack {
            let projectLogs = appState.consoleLogs.filter { $0.projectId == currentProject.id }.reversed()
            List {
                if projectLogs.isEmpty {
                    Text("暂无 JS 控制台输出（支持 console.log / warn / error 与未捕获异常）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(projectLogs)) { log in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(log.level.uppercased())
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(logBadgeColor(log.level).opacity(0.2))
                                    .foregroundColor(logBadgeColor(log.level))
                                    .clipShape(Capsule())
                                Spacer()
                                Text(log.timestamp, style: .time)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Text(log.message)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("WebView 控制台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清空") {
                        appState.consoleLogs.removeAll { $0.projectId == currentProject.id }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showConsoleSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func switchProjectMode() {
        let nextMode: ProjectMode = currentProject.mode == .app ? .reader : .app
        _ = try? appState.store.updateProjectMetadata(id: currentProject.id, mode: nextMode)
        appState.reloadProjectsFromDisk()
        appState.showToast("已切换为 \(nextMode.displayName)")
    }

    private func logBadgeColor(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .orange
        case "info": return .blue
        default: return .secondary
        }
    }
}
