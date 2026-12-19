import Foundation
import Security

struct RelayNode: Identifiable, Codable {
    let id: UUID
    let name: String
    let http3: URL?
    let http2: URL?
    let headers: [String: String]
    let rawPublicKeys: [Data]?
    let allowToggle: Bool
    let customMode: RelayMode?

    init(name: String, config: PendingNetRelayConfiguration) {
        id = UUID()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = title.isEmpty ? (config.http3 ?? config.http2)?.host ?? "Relay" : title
        http3 = config.http3
        http2 = config.http2
        headers = config.headers
        rawPublicKeys = config.rawPublicKeys
        allowToggle = config.allowToggle
        customMode = config.rules.count > 0 ? config.rules.mode : nil
    }

    func matches(_ configuration: PendingNetRelayConfiguration) -> Bool {
        guard http3 == configuration.http3, http2 == configuration.http2,
              headers == configuration.headers, rawPublicKeys == configuration.rawPublicKeys, allowToggle == configuration.allowToggle else { return false }
        if configuration.rules.count == 0 { return customMode == nil }
        guard customMode == configuration.rules.mode,
              let data = try? Data(contentsOf: rulesURL),
              let rules = try? JSONDecoder().decode(RelayRules.self, from: data) else { return false }
        return rules == configuration.rules
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.pendingname.pendingnet.relay.v1",
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrSynchronizable as String: true]
    }

    static func all() throws -> [RelayNode] {
        var query = Self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let values = result as? [Data] else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try values.map { try JSONDecoder().decode(Self.self, from: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(rules: RelayRules) throws {
        if customMode != nil {
            try JSONEncoder().encode(rules).write(to: rulesURL, options: .atomic)
        }
        var query = Self.query
        query[kSecAttrAccount as String] = id.uuidString
        query[kSecValueData as String] = try JSONEncoder().encode(self)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            try? FileManager.default.removeItem(at: rulesURL)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    func delete() throws {
        var query = Self.query
        query[kSecAttrAccount as String] = id.uuidString
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        try? FileManager.default.removeItem(at: rulesURL)
    }

    private var rulesURL: URL {
        get throws { try Self.directory.appendingPathComponent(id.uuidString + ".json") }
    }

    private static var directory: URL {
        get throws {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let path = base.appendingPathComponent("PendingNet/Relay", isDirectory: true)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            return path
        }
    }

    // User-provided routing scopes stay local. Never substitute a downloaded list for one.
    func rules(_ mode: RelayMode, refresh: Bool) async throws -> (rules: RelayRules, saveCache: (() throws -> Void)?) {
        guard mode != .global else { return (RelayRules(), nil) }
        if mode == customMode {
            guard let data = try? Data(contentsOf: rulesURL) else {
                throw NSError(domain: "PendingNet", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "本设备缺少此节点的分流规则，请在本机重新导入描述文件。"
                ])
            }
            let rules = try JSONDecoder().decode(RelayRules.self, from: data)
            guard rules.mode == mode else { throw PendingNetRelayConfiguration.Invalid.domain }
            return (rules, nil)
        }
        let compact = mode == .allow
        let file = try Self.directory.appendingPathComponent(compact ? "compact-direct.list" : "gfw.txt")
        let parse: (String) throws -> RelayRules = compact
            ? RelayRules.parseCompactWhitelist
            : { try RelayRules.parse($0, mode: .block) }
        if !refresh, let cache = try? String(contentsOf: file, encoding: .utf8),
           let rules = try? parse(cache) {
            return (rules, nil)
        }

        let urls = compact ? [
            URL(string: "https://raw.githubusercontent.com/Clash-FX/cn-apps-direct-domains/main/apps-direct-domains.list")!,
            URL(string: "https://cdn.jsdelivr.net/gh/Clash-FX/cn-apps-direct-domains@main/apps-direct-domains.list")!
        ] : [
            URL(string: "https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/gfw.txt")!
        ]
        var lastError: Error = URLError(.badServerResponse)
        for url in urls {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 5_000_000,
                      let text = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
                let rules = try parse(text)
                return (rules, { try data.write(to: file, options: .atomic) })
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }
}
