import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct AddRelay: View {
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
                        TextField("HTTP/3", text: $h3, prompt: Text(verbatim: "https://relay.example:19444"))
                        TextField("HTTP/2", text: $h2, prompt: Text(verbatim: "https://relay.example:19444"))
                        SecureField("Authorization", text: $authorization, prompt: Text("可选，含 Basic 等前缀"))
                    }
                }
                Text("只导入可信文件。节点和认证信息保存在钥匙串，随 iCloud 钥匙串同步。描述文件中的规则仅保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .buttonStyle(PendingQuietButtonStyle())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .navigationTitle("添加节点")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.buttonStyle(PendingQuietButtonStyle()) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            do {
                                let config = try profile ?? PendingNetRelayConfiguration(
                                    h3: h3, h2: h2, authorization: authorization)
                                try await store.add(config, name: name)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(PendingPrimaryButtonStyle()).disabled(store.busy)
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
