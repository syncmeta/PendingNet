import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import Sparkle
#endif

@main
@MainActor
struct PendingNetApp: App {
    @StateObject private var store = RelayStore()
    #if os(macOS)
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    var body: some Scene {
        WindowGroup {
            RelayPanel(store: store)
                #if os(macOS)
                .frame(minWidth: 410, idealWidth: 470, minHeight: 440, idealHeight: 560)
                #endif
        }
        #if os(macOS)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updater.checkForUpdates(nil) }
            }
        }
        #endif
        #if os(macOS)
        MenuBarExtra("PendingNet", systemImage: store.enabled ? "checkmark.shield.fill" : "network") {
            RelayPanel(store: store)
                .frame(width: 390, height: 460)
        }.menuBarExtraStyle(.window)
        #endif
    }
}

@MainActor
struct RelayPanel: View {
    @ObservedObject var store: RelayStore
    @Environment(\.scenePhase) private var phase
    @State private var adding = false
    @State private var removing: RelayNode?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: Binding(get: { store.enabled }, set: { value in
                        Task { await store.change(enabled: value) }
                    })) {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Network Relay").font(.headline)
                                Text(store.enabled ? "系统已启用" : "已关闭")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "network")
                                .font(.title2).foregroundStyle(store.enabled ? Color.green : Color.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(store.current == nil && !store.enabled)
                    HStack(spacing: 10) {
                        ForEach(RelayMode.allCases, id: \.self) { mode in
                            Button {
                                Task { await store.change(mode: mode) }
                            } label: {
                                Text(mode.rawValue).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(RelayButtonStyle(selected: store.mode == mode))
                        }
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("分流模式")
                    .disabled(store.current == nil)
                    Text(store.mode.hint).font(.callout).foregroundStyle(.secondary)
                    if store.mode != .global, let node = store.current {
                        HStack {
                            if node.customMode == store.mode {
                                Text("来自描述文件")
                            } else {
                                Button("更新规则") { Task { await store.change(refresh: true) } }
                            }
                            Spacer()
                            if store.enabled { Text("\(store.ruleCount) 条规则") }
                        }.font(.caption)
                    }
                }
                if let message = store.message {
                    Section {
                        Text(message).font(.callout).textSelection(.enabled)
                        Button("重新载入") { store.message = nil; Task { await store.reload() } }
                    }
                }
                Section("中继节点") {
                    ForEach(store.nodes) { node in
                        HStack {
                            Button {
                                Task { await store.change(node: node) }
                            } label: {
                                HStack {
                                    Image(systemName: store.selected == node.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(store.selected == node.id ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(node.name).font(.body.weight(.medium))
                                        Text([node.http3 == nil ? nil : "HTTP/3", node.http2 == nil ? nil : "HTTP/2"]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(RelayButtonStyle(selected: store.selected == node.id))
                            Button(role: .destructive) { removing = node } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(store.enabled)
                            .accessibilityLabel("删除节点")
                        }.padding(.vertical, 4)
                    }
                    Button { adding = true } label: {
                        Label("添加节点", systemImage: "plus").frame(maxWidth: .infinity)
                    }.padding(.vertical, 5)
                }
                if store.nodes.isEmpty {
                    Text("导入中继描述文件或手动填写 HTTPS 地址。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .listStyle(.inset)
            .buttonStyle(RelayButtonStyle())
            #if os(iOS)
            .listRowSpacing(6)
            #endif
            .disabled(store.busy)
            .navigationTitle("PendingNet")
            .toolbar {
                ToolbarItem { if store.busy { ProgressView().controlSize(.small) } }
            }
        }
        .sheet(isPresented: $adding) { AddRelay(store: store) }
        .confirmationDialog("从钥匙串删除此节点？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { node in
            Button("删除 \(node.name)", role: .destructive) { Task { await store.delete(node) } }
        } message: { _ in Text("已同步的设备也将删除该节点。") }
        .task { await store.reload() }
        .onChange(of: phase) { _, next in
            if next == .active { Task { await store.reload() } }
        }
    }
}

@MainActor
private struct AddRelay: View {
    @ObservedObject var store: RelayStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var h3 = ""
    @State private var h2 = ""
    @State private var authorization = ""
    @State private var importing = false
    @State private var profile: PendingNetRelayConfiguration?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("导入 .mobileconfig") { importing = true }
                    TextField("节点名称（可选）", text: $name)
                }
                if let profile {
                    Section("确认中继地址") {
                        if let url = profile.http3 { Text("HTTP/3  \(url.absoluteString)") }
                        if let url = profile.http2 { Text("HTTP/2  \(url.absoluteString)") }
                        Text("文件包含 \(profile.rules.count) 条规则")
                        Button("改为手动填写") { self.profile = nil }
                    }
                } else {
                    Section("至少填写一个中继地址") {
                        TextField("HTTP/3 · https://relay.example:19444", text: $h3)
                        TextField("HTTP/2 · https://relay.example:19444", text: $h2)
                        SecureField("Authorization（可选，含 Basic 等前缀）", text: $authorization)
                    }
                }
                Text("只导入可信文件。节点和认证信息保存在钥匙串，随 iCloud 钥匙串同步。描述文件中的规则仅保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .buttonStyle(RelayButtonStyle())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .navigationTitle("添加节点")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.buttonStyle(RelayButtonStyle()) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            let config = try profile ?? PendingNetRelayConfiguration(
                                h3: h3, h2: h2, authorization: authorization)
                            try store.add(config, name: name)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.buttonStyle(RelayButtonStyle(selected: true)).disabled(store.busy)
                }
            }
        }
        #if os(macOS)
        .frame(width: 465, height: 420)
        #endif
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                profile = try PendingNetRelayConfiguration(profile: file.read(upToCount: 2_000_001) ?? Data())
                error = nil
            } catch {
                profile = nil
                self.error = error.localizedDescription
            }
        }
    }
}
