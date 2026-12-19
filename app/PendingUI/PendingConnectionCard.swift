import SwiftUI

/// 两端连接页共用的卡片外壳。卡内放什么仍由各端组合，平台专属功能不会混进来。
struct PendingConnectionCard<Content: View>: View {
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 状态药丸与连接动作。输入只有显示状态和回调；授权、隧道等语义由调用端处理。
struct PendingConnectionHeader: View {
    enum Action {
        case toggle(isOn: Bool, enabled: Bool = true)
        case button(title: String, enabled: Bool = true)
    }

    let statusText: String
    let statusKind: PendingStatusPill.Kind
    var showsStatus = true
    var isBusy = false
    let action: Action
    let onAction: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch action {
            case .toggle(let isOn, let enabled):
                Toggle("连接", isOn: Binding(
                    get: { isOn },
                    set: onAction
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PendingNetTheme.Palette.accent)
                .disabled(!enabled)
            case .button(let title, let enabled):
                Button(LocalizedStringKey(title)) { onAction(true) }
                    .buttonStyle(PendingPrimaryButtonStyle())
                    .disabled(!enabled)
            }
            if isBusy { ProgressView().controlSize(.small) }
            if showsStatus { PendingStatusPill(text: statusText, kind: statusKind) }
            Spacer()
        }
    }
}
