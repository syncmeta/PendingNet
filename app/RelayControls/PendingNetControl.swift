import SwiftUI
import WidgetKit

@main
struct PendingNetControls: WidgetBundle {
    var body: some Widget {
        PendingNetRelayControl()
    }
}

struct PendingNetRelayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RelayControlState.kind, provider: Provider()) { enabled in
            #if os(iOS)
            ControlWidgetToggle("Network Relay", isOn: enabled, action: RelayToggleIntent()) { enabled in
                Label {
                    Text(enabled ? "已启用" : "已关闭")
                } icon: {
                    Image("PendingNetControlIconIOS", bundle: .main)
                }
            }
            #else
            ControlWidgetToggle(isOn: enabled, action: RelayToggleIntent()) {
                Label("Network Relay", image: .pendingNetControlIcon)
            } valueLabel: { enabled in
                Text(enabled ? "已启用" : "已关闭")
            }
            #endif
        }
        .displayName("PendingNet")
        .description("开关当前选择的 Network Relay 节点。")
    }

    private struct Provider: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool { RelayControlState.read() }
    }
}
