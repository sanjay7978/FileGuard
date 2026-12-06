import FileGuardCore
import SwiftUI

/// The main window: sidebar navigation, toolbar, status banners and the file-details inspector.
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } detail: {
            VStack(spacing: 0) {
                BannerStack().padding(.horizontal, 16).padding(.top, 8)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .inspector(isPresented: $model.showInspector) {
            Group {
                if let id = model.inspectedRecordID {
                    FileDetailView(recordID: id).id(id)
                } else {
                    ContentUnavailableView("No file selected", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Select a change or a search result to see its history."))
                }
            }
            .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
        .navigationTitle(model.isDemo ? "FileGuard — Demo" : "FileGuard")
        .navigationSubtitle(model.status.title)
        .toolbar { MainToolbar() }
        .sheet(isPresented: $model.showOnboarding) { OnboardingView() }
        .frame(minWidth: 820, idealWidth: 1180, maxWidth: .infinity, minHeight: 520, idealHeight: 760, maxHeight: .infinity)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection ?? .dashboard {
        case .dashboard: DashboardView()
        case .activity: ActivityView()
        case .search: SearchView()
        case .folders: FoldersView()
        case .incidents: IncidentsView()
        case .recovery: RecoveryView()
        case .developer: DeveloperSessionsView()
        }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                ForEach(SidebarItem.available) { item in
                    Label(item.title, systemImage: item.symbol)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            if !SidebarItem.comingLater.isEmpty { Section("Coming Later") {
                ForEach(SidebarItem.comingLater) { item in
                    HStack {
                        Label(item.title, systemImage: item.symbol).foregroundStyle(.secondary)
                        Spacer()
                        if let p = item.plannedPhase { ComingLaterBadge(phase: p) }
                    }
                    .tag(item)
                    .accessibilityLabel("\(item.title), not available yet")
                }
            } }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarStatus().padding(10) }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .folders: model.unavailableFolders.count
        case .incidents: model.openIncidentCount
        case .developer: model.activeSession == nil ? 0 : 1
        default: 0
        }
    }
}

private struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.status.symbolName).foregroundStyle(model.status.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.status.title).font(.caption.weight(.medium)).lineLimit(2)
                if model.isDemo { Text("Simulated data").font(.caption2).foregroundStyle(.purple) }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

private struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isDemo {
                DemoBadge().help("Everything shown is simulated demo data")
            }
            Button {
                Task { await model.togglePause() }
            } label: {
                Label(model.status.isPaused ? "Resume Monitoring" : "Pause Monitoring",
                      systemImage: model.status.isPaused ? "play.fill" : "pause.fill")
            }
            .disabled(!model.canTogglePause)
            .help(model.status.isPaused ? "Resume recording changes" : "Stop recording changes until you resume")

            Button {
                Task { if let url = await FolderPicker.choose() { await model.addFolder(url) } }
            } label: {
                Label("Add Folder", systemImage: "folder.badge.plus")
            }
            .disabled(model.isDemo)
            .help(model.isDemo ? "Not available in demo mode" : "Choose a folder to monitor")

            Button {
                model.showInspector.toggle()
            } label: {
                Label("File Details", systemImage: "sidebar.right")
            }
            .help("Show or hide file details")
        }
    }
}

/// Status messages that need attention. Each explains what to do next.
private struct BannerStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            if model.isDemo {
                Banner(style: .demo, title: "Demo mode — all activity shown is simulated",
                       message: "Nothing here describes real files on this Mac. Relaunch without --demo to monitor real folders.")
            }
            if let e = model.startupError {
                Banner(style: .error, title: e.errorDescription ?? "Startup problem", message: e.recoverySuggestion)
            }
            if let e = model.lastError {
                Banner(style: .warning, title: e.errorDescription ?? "Something went wrong", message: e.recoverySuggestion,
                       dismiss: { model.lastError = nil })
            }
            ForEach(model.unavailableFolders) { f in
                Banner(style: .warning, title: "“\(f.folder.displayName)” can't be monitored",
                       message: "\(f.state.title). Nothing is assumed deleted. FileGuard retries automatically; if access was lost, choose the folder again.",
                       actionTitle: "Choose Again…") {
                    Task {
                        if let url = await FolderPicker.choose(message: "Select “\(f.folder.displayName)” again to restore FileGuard's access.",
                                                               prompt: "Restore Access",
                                                               directory: URL(fileURLWithPath: f.folder.path).deletingLastPathComponent()) {
                            await model.relinkFolder(f.folder.id, to: url)
                        }
                    }
                }
            }
        }
    }
}
