import SwiftUI
#if os(macOS) && !PENDINGNET_APP_STORE
import Sparkle
#endif

@main
@MainActor
struct PendingNetApp: App {
    @StateObject private var store = RelayStore.shared
    @StateObject private var toast = PendingToastCenter()
    @Environment(\.scenePhase) private var phase
    @State private var adding = false
    @State private var importError: String?
    #if os(macOS)
    @State private var section: PendingNetSection? = .connection
    @Environment(\.openWindow) private var openWindow
    #if !PENDINGNET_APP_STORE
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("PendingNet", id: "main") {
            observe(NavigationSplitView {
                List(selection: $section) {
                    ForEach([PendingNetSection.connection, .settings]) { destination in
                        Label(destination.title, systemImage: destination.icon)
                            .tag(destination)
                    }
                }
                .listStyle(.sidebar)
                .tint(.accentColor)
                .navigationSplitViewColumnWidth(min: 172, ideal: 196, max: 224)
            } detail: {
                if section == .settings { settings } else { panel }
            }
            .navigationSplitViewStyle(.balanced)
            .frame(minWidth: 640, minHeight: 440))
        }
        .defaultSize(width: 640, height: 440)
        #if !PENDINGNET_APP_STORE
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updater.checkForUpdates(nil) }
            }
        }
        #endif
        MenuBarExtra {
            menu
        } label: {
            Image(store.enabled ? "PendingNetMenuBarIcon" : "PendingNetMenuBarIconIdle")
                .renderingMode(.template)
                .opacity(store.enabled ? 1 : 0.5)
                .accessibilityLabel("PendingNet")
        }
        #else
        WindowGroup {
            observe(TabView {
                NavigationStack { panel }
                    .tabItem { Label("连接", image: .pendingNetConnectionTabIcon) }
                NavigationStack { settings.navigationTitle("设置") }
                    .tabItem { Label("设置", systemImage: "gearshape") }
            })
        }
        #endif
    }

    private var panel: some View {
        RelayPanel(store: store, adding: $adding)
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button("更新规则") { Task { await store.change(refresh: true) } }
                    .disabled(store.current == nil || store.busy || store.mode == .global ||
                              store.current?.customMode == store.mode)
                #if os(macOS) && !PENDINGNET_APP_STORE
                Button("检查更新…") { updater.checkForUpdates(nil) }
                #else
                Link("检查更新…", destination: URL(string: "https://testflight.apple.com/join/g9jrafTR")!)
                #endif
                Link(destination: URL(string: "https://github.com/syncmeta/PendingNet")!) {
                    Label("GitHub", systemImage: "arrow.up.right")
                }
                .font(PendingNetTheme.Fonts.chrome)
                .foregroundStyle(PendingNetTheme.Palette.accent)
                .buttonStyle(.plain)
            }
            .buttonStyle(PendingQuietButtonStyle())
            .padding(PendingNetTheme.Metrics.gutter)
            .frame(maxWidth: PendingNetTheme.Metrics.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(PendingNetTheme.Palette.canvas.ignoresSafeArea())
    }

    private func observe<Content: View>(_ content: Content) -> some View {
        content
            .tint(PendingNetTheme.Palette.accent)
            .task { await store.reload(requestPermission: phase == .active) }
            .onChange(of: phase) { _, next in
                if next == .active { Task { await store.reload(requestPermission: true) } }
            }
            .onChange(of: store.message) { _, value in
                if let value { toast.show(value, kind: store.messageKind) }
            }
            .overlay(alignment: .top) { PendingToastOverlay(center: toast) }
            .sheet(isPresented: $adding, onDismiss: {
                importError = nil
            }) {
                PendingPasteImportSheet(
                    busy: store.busy,
                    hint: "一行一条",
                    error: importError,
                    onImport: { text in
                        Task {
                            importError = nil
                            do {
                                let count = try await store.importSubscriptions(text)
                                adding = false
                                if store.message == nil {
                                    toast.show(count == 0 ? "节点已导入" : "已导入 \(count) 个节点", kind: .success)
                                }
                            } catch { importError = error.localizedDescription }
                        }
                    },
                    onCancel: { adding = false }
                )
                .interactiveDismissDisabled(store.busy)
            }
    }

    #if os(macOS)
    private var menu: some View {
        Group {
            Toggle("连接", isOn: Binding(get: { store.enabled }, set: { on in
                Task { await store.change(enabled: on) }
            }))
            .disabled(store.busy || (!store.enabled && store.current == nil))
            Divider()
            Picker("路由", selection: Binding(get: { store.mode }, set: { mode in
                Task { await store.change(mode: mode) }
            })) {
                ForEach([RelayMode.global, .allow, .block], id: \.self) { mode in
                    Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .disabled(store.busy || store.current == nil)
            Menu("节点") {
                ForEach(store.nodes) { node in
                    Button {
                        Task { await store.change(node: node) }
                    } label: {
                        if node.id == store.selected {
                            Label(node.name, systemImage: "checkmark")
                        } else { Text(verbatim: node.name) }
                    }
                }
                Button("导入") { open(.connection); adding = true }
            }
            .disabled(store.busy)
            Divider()
            Button("打开主窗口") { open(.connection) }
            Button("设置") { open(.settings) }.keyboardShortcut(",")
            Button("退出 PendingNet") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }

    private func open(_ destination: PendingNetSection) {
        section = destination
        openWindow(id: "main")
        NSApplication.shared.activate()
    }
    #endif
}
