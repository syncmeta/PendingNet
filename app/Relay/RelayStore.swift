import NetworkExtension
import SwiftUI

@MainActor
final class RelayStore: ObservableObject {
    @Published private(set) var nodes: [RelayNode] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var mode = RelayMode.block
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var ruleCount = 0
    @Published var message: String?
    private let manager = NERelayManager.shared()
    private let defaults = UserDefaults.standard
    var current: RelayNode? { nodes.first { $0.id == selected } }

    func reload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            nodes = try RelayNode.all()
            selected = defaults.string(forKey: "relay.node").flatMap(UUID.init(uuidString:))
            if current == nil { selected = nodes.first?.id }
            mode = defaults.string(forKey: "relay.mode").flatMap(RelayMode.init(rawValue:)) ?? current?.customMode ?? .block
            try await readSystem()
        } catch { message = error.localizedDescription }
    }

    private func readSystem() async throws {
        try await manager.loadFromPreferences()
        enabled = manager.isEnabled && manager.relays?.first != nil
        guard enabled, let relay = manager.relays?.first else { ruleCount = 0; return }
        let rules = RelayRules(match: manager.matchDomains, exact: manager.matchFQDNs,
                               exclude: manager.excludedDomains, excludeExact: manager.excludedFQDNs)
        ruleCount = rules.count
        mode = rules.mode
        let matches = nodes.filter { $0.http3 == relay.http3RelayURL && $0.http2 == relay.http2RelayURL &&
            $0.headers == relay.additionalHTTPHeaderFields }
        if !matches.contains(where: { $0.id == selected }) { selected = matches.first?.id }
    }

    private func remember(_ id: UUID?, _ mode: RelayMode) {
        selected = id
        self.mode = mode
        defaults.set(id?.uuidString, forKey: "relay.node")
        defaults.set(mode.rawValue, forKey: "relay.mode")
    }

    func add(_ config: PendingNetRelayConfiguration, name: String) throws {
        let node = RelayNode(name: name, config: config)
        try node.save(rules: config.rules)
        nodes.append(node)
        if !enabled && current == nil { remember(node.id, node.customMode ?? .block) }
    }

    func delete(_ node: RelayNode) async {
        guard !busy, !enabled else { return }
        busy = true
        defer { busy = false }
        do {
            try await readSystem()
            guard !enabled else { return }
            if let relay = manager.relays?.first, relay.http3RelayURL == node.http3,
               relay.http2RelayURL == node.http2, relay.additionalHTTPHeaderFields == node.headers {
                try await manager.removeFromPreferences()
            }
            try node.delete()
            nodes.removeAll { $0.id == node.id }
            if selected == node.id { remember(nodes.first?.id, nodes.first?.customMode ?? .block) }
        } catch { message = error.localizedDescription }
    }

    func change(node: RelayNode? = nil, mode: RelayMode? = nil, enabled: Bool? = nil, refresh: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        let target = node ?? current
        let scope = mode ?? self.mode
        let active = enabled ?? self.enabled
        do {
            if enabled == false {
                try await manager.loadFromPreferences()
                if manager.relays?.first != nil {
                    manager.isEnabled = false
                    try await manager.saveToPreferences()
                }
                try await readSystem()
                return
            }
            guard let target else { return }
            // Remove a disabled stale selection so Settings cannot reactivate the previous node.
            if !active && !refresh {
                try await manager.loadFromPreferences()
                if manager.relays?.first != nil {
                    guard !manager.isEnabled else { try await readSystem(); return }
                    try await manager.removeFromPreferences()
                }
                remember(target.id, scope)
                return
            }
            let rules = try await target.rules(scope, refresh: refresh)
            if active {
                try await manager.loadFromPreferences()
                let relay = NERelay()
                relay.http3RelayURL = target.http3
                relay.http2RelayURL = target.http2
                relay.additionalHTTPHeaderFields = target.headers
                manager.localizedDescription = "PendingNet · " + target.name
                manager.relays = [relay]
                manager.matchDomains = rules.match
                manager.matchFQDNs = rules.exact
                manager.excludedDomains = rules.exclude
                manager.excludedFQDNs = rules.excludeExact
                manager.isUIToggleEnabled = target.allowToggle
                manager.isEnabled = true
                try await manager.saveToPreferences()
            }
            remember(target.id, scope)
            if active { try await readSystem() }
            if refresh { message = "已更新 \(rules.count) 条域名规则" }
        } catch {
            try? await readSystem()
            message = error.localizedDescription
        }
    }
}
