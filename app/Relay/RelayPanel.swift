import SwiftUI

@MainActor
struct RelayPanel: View {
    @ObservedObject var store: RelayStore
    @StateObject private var latency = RelayLatency()
    @State private var editing = false
    @State private var removing: RelayNode?
    @Binding var adding: Bool

    var body: some View {
        ScrollView {
            PendingConnectionCard {
                PendingConnectionHeader(
                    statusText: store.enabled ? "系统已启用" : "已关闭",
                    statusKind: store.enabled ? .success : .neutral,
                    showsStatus: false,
                    isBusy: store.busy,
                    action: .toggle(isOn: store.enabled, enabled: !store.busy && (store.current != nil || store.enabled))
                ) { value in
                    Task { await store.change(enabled: value) }
                }

                PendingPillPicker(
                    options: [RelayMode.global, .allow, .block].map { .init($0, $0.rawValue) },
                    selection: store.mode
                ) { mode in
                    Task { await store.change(mode: mode) }
                }
                .disabled(store.current == nil || store.busy)

                nodes.padding(.top, 10)
            }
            .padding(PendingNetTheme.Metrics.gutter)
            .padding(.top, 26)
            .frame(maxWidth: PendingNetTheme.Metrics.readableWidth)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(PendingNetTheme.Palette.canvas.ignoresSafeArea())
        .alert("删除节点？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { node in
            Button("删除", role: .destructive) { Task { await store.delete(node) } }
        } message: { _ in
            Text("已同步的设备也将删除该节点。")
        }
    }

    private var nodes: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer()
                if !store.nodes.isEmpty {
                    Button(editing ? "完成" : "编辑") { editing.toggle() }
                        .disabled(store.enabled)
                    Button("测延迟") { Task { await latency.measure(store.nodes) } }
                        .disabled(latency.measuring)
                }
                Button("导入") { adding = true }
            }
            .buttonStyle(PendingQuietButtonStyle())
            if store.nodes.isEmpty {
                Text("还没有节点，点“导入”粘贴订阅链接。")
                    .font(PendingNetTheme.Fonts.caption)
                    .foregroundStyle(PendingNetTheme.Palette.inkMuted)
            } else {
                VStack(spacing: 12) {
                    ForEach(store.nodes) { node in
                        row(node)
                    }
                }
            }
        }
        .disabled(store.busy)
        .onChange(of: store.enabled) { _, enabled in
            if enabled { editing = false }
        }
    }

    private func row(_ node: RelayNode) -> some View {
        let selected = node.id == store.selected
        let address = (node.http3 ?? node.http2)?.host
        return HStack(spacing: 10) {
            if editing {
                Button(role: .destructive) { removing = node } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(PendingNetTheme.Palette.danger)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除")
            }
            Button {
                guard !selected else { return }
                Task { await store.change(node: node) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PendingNetTheme.Palette.accent)
                        .opacity(selected ? 1 : 0)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: node.name)
                            .font(PendingNetTheme.Fonts.body.monospaced())
                            .foregroundStyle(PendingNetTheme.Palette.ink)
                        if let address, node.name != address {
                            Text(verbatim: address)
                                .font(PendingNetTheme.Fonts.caption.monospaced())
                                .foregroundStyle(PendingNetTheme.Palette.inkMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editing)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                Button("删除", role: .destructive) { removing = node }
                    .disabled(store.enabled)
            }
            if let result = latency.results[node.id] {
                switch result {
                case .measuring:
                    ProgressView().controlSize(.small).accessibilityLabel("正在测延迟")
                case .measured(let duration, let transport):
                    Text("\(duration) ms · \(transport)")
                        .font(PendingNetTheme.Fonts.caption.monospacedDigit())
                        .foregroundStyle(PendingNetTheme.Palette.inkMuted)
                case .failed:
                    Text("不通")
                        .font(PendingNetTheme.Fonts.caption)
                        .foregroundStyle(PendingNetTheme.Palette.danger)
                case .unsupported:
                    Text("无法测量")
                        .font(PendingNetTheme.Fonts.caption)
                        .foregroundStyle(PendingNetTheme.Palette.inkMuted)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(
            Capsule().fill(PendingNetTheme.Palette.surface)
                .shadow(color: PendingNetTheme.Palette.capsuleShadow, radius: 6)
        )
    }
}
