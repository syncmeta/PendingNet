import AppIntents
import Foundation


@available(iOS 27.0, macOS 27.0, *)
struct RelayToggleIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Network Relay"
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "网络中继")
    var value: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        try await apply()
        return .result()
    }

    @MainActor
    private func apply() async throws {
        #if PENDINGNET_CONTROL_EXTENSION
        throw RelayControlError.unavailable
        #else
        try await RelayStore.shared.setFromControl(value)
        #endif
    }
}

enum RelayControlError: LocalizedError {
    case unavailable

    var errorDescription: String? { "无法切换中继。请打开 PendingNet 检查节点和分流规则。" }
}
