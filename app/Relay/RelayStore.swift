import NetworkExtension
import OSLog
import SwiftUI
import WidgetKit

@MainActor
final class RelayStore: ObservableObject {
    static let shared = RelayStore()
    @Published private(set) var nodes: [RelayNode] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var mode = RelayMode.block
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var ruleCount = 0
    @Published private(set) var message: String?
    private(set) var messageKind: PendingStatusPill.Kind = .danger
    private let manager = NERelayManager.shared()
    private let defaults = UserDefaults.standard
    #if os(iOS)
    private var attemptedEmptySetup = false
    private var attemptedNodeSetup = false
    #endif
    var current: RelayNode? { nodes.first { $0.id == selected } }

    func reload(requestPermission: Bool = false) async {
        guard !busy else { return }
        busy = true
        message = nil
        messageKind = .danger
        defer { busy = false }
        do {
            nodes = try RelayNode.all()
            selected = defaults.string(forKey: "relay.node").flatMap(UUID.init(uuidString:))
            if current == nil { selected = nodes.first?.id }
            mode = defaults.string(forKey: "relay.mode").flatMap(RelayMode.init(rawValue:)) ?? current?.customMode ?? .block
            try await readSystem()
            #if os(iOS)
            if requestPermission { await requestStartupPermission() }
            #endif
        } catch { message = error.localizedDescription }
    }

    #if os(iOS)
    private func requestStartupPermission() async {
        guard !attemptedNodeSetup, !manager.isEnabled, manager.relays?.isEmpty != false,
              !defaults.bool(forKey: "relay.permissionPrepared") else { return }

        do {
            if let current {
                attemptedNodeSetup = true
                let (rules, saveCache) = try await current.rules(mode, refresh: false)
                try saveCache?()
                configure(current, rules: rules, enabled: false, allowsSystemToggle: false)
            } else {
                guard !attemptedEmptySetup else { return }
                attemptedEmptySetup = true
                manager.localizedDescription = "PendingNet"
                manager.isUIToggleEnabled = false
                manager.isEnabled = false
            }
            try await manager.saveToPreferences()
            defaults.set(true, forKey: "relay.permissionPrepared")
            Logger(subsystem: "com.pendingname.pendingnet", category: "Relay").notice("Startup relay configuration saved")
        } catch {
            let failure = error as NSError
            Logger(subsystem: "com.pendingname.pendingnet", category: "Relay").error(
                "Startup relay configuration rejected: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            if attemptedNodeSetup { message = configurationMessage(error, mode: mode) }
        }
        try? await readSystem()
    }
    #endif

    private func readSystem() async throws {
        try await manager.loadFromPreferences()
        enabled = manager.isEnabled && manager.relays?.first != nil
        if #available(iOS 27.0, macOS 27.0, *) {
            RelayControlState.write(enabled)
            ControlCenter.shared.reloadControls(ofKind: RelayControlState.kind)
        }
        guard enabled, let relay = manager.relays?.first else { ruleCount = 0; return }
        let rules = configuredRules
        ruleCount = rules.count
        mode = rules.mode
        let matches = nodes.filter { matchesRelay($0, relay) }
        if !matches.contains(where: { $0.id == selected }) { selected = matches.first?.id }
    }

    private var configuredRules: RelayRules {
        RelayRules(match: manager.matchDomains, exact: manager.matchFQDNs,
                   exclude: manager.excludedDomains, excludeExact: manager.excludedFQDNs)
    }

    private func matchesRelay(_ node: RelayNode, _ relay: NERelay) -> Bool {
        node.http3 == relay.http3RelayURL && node.http2 == relay.http2RelayURL &&
            node.headers == relay.additionalHTTPHeaderFields && node.rawPublicKeys == relay.rawPublicKeys
    }

    private func remember(_ id: UUID?, _ mode: RelayMode) {
        selected = id
        self.mode = mode
        defaults.set(id?.uuidString, forKey: "relay.node")
        defaults.set(mode.rawValue, forKey: "relay.mode")
    }

    func add(_ config: PendingNetRelayConfiguration, name: String) async throws {
        guard !busy else { throw CocoaError(.userCancelled) }
        _ = try add([RelaySubscription.Entry(name: name, configuration: config)])
        #if os(iOS)
        await reload(requestPermission: true)
        #endif
    }

    func importSubscriptions(_ text: String) async throws -> Int {
        guard !busy else { throw CocoaError(.userCancelled) }
        let imported: (count: Int, last: RelayNode?)
        do {
            busy = true
            message = nil
            defer { busy = false }
            imported = try add(try await RelaySubscription.load(text))
        }
        if let last = imported.last {
            #if os(macOS)
            await change(node: last, enabled: true)
            #else
            if !enabled {
                await change(node: last)
                if message == nil { await reload(requestPermission: true) }
            }
            #endif
        }
        return imported.count
    }

    private func add(_ entries: [RelaySubscription.Entry]) throws -> (count: Int, last: RelayNode?) {
        var added: [RelayNode] = []
        var last: RelayNode?
        do {
            for entry in entries {
                let config = entry.configuration
                if let existing = (nodes + added).first(where: { $0.matches(config) }) {
                    last = existing
                    continue
                }
                let node = RelayNode(name: entry.name, config: config)
                try node.save(rules: config.rules)
                added.append(node)
                last = node
            }
        } catch {
            var surviving: [RelayNode] = []
            for node in added.reversed() {
                do { try node.delete() } catch { surviving.append(node) }
            }
            nodes.append(contentsOf: surviving.reversed())
            throw error
        }

        nodes.append(contentsOf: added)
        if !enabled && current == nil, let first = added.first {
            remember(first.id, first.customMode ?? .block)
        }
        return (added.count, last)
    }

    func setFromControl(_ value: Bool) async throws {
        guard !busy else { throw RelayControlError.unavailable }
        await reload()
        if let message { throw NSError(domain: "PendingNet.Relay", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        if enabled == value { return }
        await change(enabled: value)
        guard enabled == value else {
            if let message {
                throw NSError(domain: "PendingNet.Relay", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
            }
            throw RelayControlError.unavailable
        }
    }

    func delete(_ node: RelayNode) async {
        guard !busy, !enabled else { return }
        busy = true
        message = nil
        messageKind = .danger
        defer { busy = false }
        do {
            try await readSystem()
            guard !enabled else { return }
            if let relay = manager.relays?.first, matchesRelay(node, relay) {
                try await manager.removeFromPreferences()
            }
            try node.delete()
            nodes.removeAll { $0.id == node.id }
            if selected == node.id { remember(nodes.first?.id, nodes.first?.customMode ?? .block) }
        } catch { message = error.localizedDescription }
    }

    private func turnOff() async throws {
        try await readSystem()
        guard manager.isEnabled else { return }

        manager.isEnabled = false
        do {
            try await manager.saveToPreferences()
        } catch let saveError {
            // Settings or Control Center may already have applied the same change.
            do { try await readSystem() } catch { throw saveError }
            if manager.isEnabled { throw saveError }
            return
        }
        try await readSystem()
        guard !manager.isEnabled else { throw RelayControlError.unavailable }
    }

    private func configure(_ node: RelayNode, rules: RelayRules, enabled: Bool, allowsSystemToggle: Bool) {
        let relay = NERelay()
        relay.http3RelayURL = node.http3
        relay.http2RelayURL = node.http2
        relay.additionalHTTPHeaderFields = node.headers
        relay.rawPublicKeys = node.rawPublicKeys
        manager.localizedDescription = "PendingNet · " + node.name
        manager.relays = [relay]
        manager.matchDomains = rules.match
        manager.matchFQDNs = rules.exact
        manager.excludedDomains = rules.exclude
        manager.excludedFQDNs = rules.excludeExact
        manager.isUIToggleEnabled = allowsSystemToggle
        manager.isEnabled = enabled
    }

    private func saveConfiguration(_ node: RelayNode, rules: RelayRules, enabled: Bool) async throws {
        let allowsSystemToggle = node.allowToggle && (enabled || manager.isUIToggleEnabled)
        if let relays = manager.relays, relays.count == 1, let relay = relays.first,
           matchesRelay(node, relay), configuredRules == rules,
           manager.localizedDescription == "PendingNet · " + node.name,
           manager.isEnabled == enabled, manager.isUIToggleEnabled == allowsSystemToggle {
            return
        }
        configure(node, rules: rules, enabled: enabled, allowsSystemToggle: allowsSystemToggle)
        try await manager.saveToPreferences()
    }

    private func configurationMessage(_ error: Error, mode: RelayMode) -> String {
        let failure = error as NSError
        if mode == .allow, failure.domain == "NEConfigurationErrorDomain", failure.code == 2,
           failure.localizedDescription.localizedCaseInsensitiveContains("configuration is too large") {
            return "完整白名单超过 Apple Relay 的配置大小上限。系统未应用白名单，原有配置已保留。"
        }
        return failure.localizedDescription
    }

    func change(node: RelayNode? = nil, mode: RelayMode? = nil, enabled: Bool? = nil, refresh: Bool = false) async {
        guard !busy else { return }
        busy = true
        message = nil
        messageKind = .danger
        defer { busy = false }
        let target = node ?? current
        let scope = mode ?? self.mode
        let active = enabled ?? self.enabled
        do {
            if enabled == false {
                try await turnOff()
                return
            }
            guard let target else { return }
            if !active && !refresh {
                try await manager.loadFromPreferences()
                guard !manager.isEnabled else { try await readSystem(); return }
                if manager.relays?.first == nil {
                    remember(target.id, scope)
                    return
                }
            }
            let (rules, saveCache) = try await target.rules(scope, refresh: refresh)
            try await manager.loadFromPreferences()
            if enabled == nil && manager.isEnabled != active {
                try await readSystem()
                return
            }
            if active || manager.relays?.first != nil {
                // Keep the existing configuration while off, including its system authorization.
                try await saveConfiguration(target, rules: rules, enabled: active)
                #if os(iOS)
                if active { defaults.set(true, forKey: "relay.permissionPrepared") }
                #endif
            }
            remember(target.id, scope)
            if active { try await readSystem() }
            try saveCache?()
            if refresh {
                messageKind = .success
                message = "已更新 \(rules.count) 条域名规则"
            }
        } catch {
            try? await readSystem()
            message = configurationMessage(error, mode: scope)
        }
    }
}
