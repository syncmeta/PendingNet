import Foundation

public struct PendingNetRelayConfiguration {
    public let http3: URL?
    public let http2: URL?
    public let domains: [String]?
    public let headers: [String: String]
    let displayName: String?
    let rawPublicKeys: [Data]?

    public enum Invalid: LocalizedError {
        case endpoint, domain, authorization, profile, publicKey

        public var errorDescription: String? {
            switch self {
            case .publicKey: return "Relay 服务器公钥无效。请重新获取节点链接。"
            case .profile: return "仅支持单个中继、单个载荷的未签名 Relay 描述文件。"
            case .endpoint: return "请填写至少一个有效的 HTTPS 中继地址，不能包含账号、密码、查询参数或片段。"
            case .domain: return "描述文件中的域名列表为空或格式有误。"
            case .authorization: return "描述文件中的中继认证头无效或不受支持。"
            }
        }
    }

    public let exactHosts: [String]?
    public let excluded: [String]?
    public let allowToggle: Bool

    // Import only the single-hop Relay subset. Never silently drop routing or TLS options.
    public init(profile: Data) throws {
        guard profile.count <= 2_000_000,
              let root = try PropertyListSerialization.propertyList(from: profile, format: nil) as? [String: Any],
              root["PayloadType"] as? String == "Configuration",
              let payloads = root["PayloadContent"] as? [[String: Any]], payloads.count == 1,
              let payload = payloads.first, payload["PayloadType"] as? String == "com.apple.relay.managed",
              let relays = payload["Relays"] as? [[String: Any]], relays.count == 1,
              let relay = relays.first,
              Set(relay.keys).isSubset(of: ["HTTP3RelayURL", "HTTP2RelayURL", "AdditionalHTTPHeaderFields", "RawPublicKeys"]),
              Set(payload.keys).isSubset(of: ["PayloadType", "PayloadVersion", "PayloadIdentifier", "PayloadUUID",
                  "PayloadDisplayName", "PayloadDescription", "PayloadOrganization", "Relays", "MatchDomains",
                  "MatchFQDNs", "ExcludedDomains", "UIToggleEnabled"]) else { throw Invalid.profile }

        let label = (payload["PayloadDisplayName"] as? String) ?? (root["PayloadDisplayName"] as? String)
        displayName = label.map { String($0.prefix(80)) }
        http3 = try Self.endpoint(relay["HTTP3RelayURL"])
        http2 = try Self.endpoint(relay["HTTP2RelayURL"])
        guard http3 != nil || http2 != nil else { throw Invalid.endpoint }
        if let keys = relay["RawPublicKeys"] {
            guard let keys = keys as? [Data], (1...4).contains(keys.count),
                  keys.allSatisfy({ (32...4096).contains($0.count) && $0.first == 0x30 }) else {
                throw Invalid.publicKey
            }
            rawPublicKeys = keys
        } else {
            rawPublicKeys = nil
        }
        domains = try Self.names(payload["MatchDomains"])
        exactHosts = try Self.names(payload["MatchFQDNs"])
        excluded = try Self.names(payload["ExcludedDomains"])
        guard let toggle = (payload["UIToggleEnabled"] ?? true) as? Bool else { throw Invalid.profile }
        allowToggle = toggle
        guard let fields = (relay["AdditionalHTTPHeaderFields"] ?? [String: String]()) as? [String: String],
              fields.count <= 1, fields.allSatisfy({ key, value in
                  ["authorization", "proxy-authorization"].contains(key.lowercased())
                      && !value.isEmpty && value.utf8.allSatisfy { (32...126).contains($0) }
              }) else { throw Invalid.authorization }
        headers = fields
    }

    private static func names(_ value: Any?) throws -> [String]? {
        guard let value else { return nil }
        guard let names = value as? [String], !names.isEmpty,
              names.allSatisfy({ validDomain($0.lowercased()) }) else { throw Invalid.domain }
        return names
    }

    static func validDomain(_ name: String) -> Bool {
        name.utf8.count <= 253 && name.components(separatedBy: ".").allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func endpoint(_ input: Any?) throws -> URL? {
        guard let input else { return nil }
        guard let text = input as? String, text.lowercased().hasPrefix("https://"),
              let url = URL(string: text, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host,
              validDomain(host.lowercased()) || (host.hasPrefix("[") && host.hasSuffix("]")),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !text.dropFirst(8).prefix(while: { $0 != "/" }).hasSuffix(":"),
              (1...65535).contains(url.port ?? 443) else { throw Invalid.endpoint }
        return url
    }
}

enum RelayMode: String, CaseIterable, Codable {
    case allow = "白名单"
    case block = "黑名单"
    case global = "全局"

    var hint: String {
        switch self {
        case .allow: return "列表内的域名直连，其他域名使用中继"
        case .block: return "仅列表内的域名使用中继"
        case .global: return "所有适用域名都使用中继"
        }
    }

}

struct RelayRules: Codable, Equatable {
    var match: [String]?
    var exact: [String]?
    var exclude: [String]?
    var excludeExact: [String]?
    var count: Int {
        [match, exact, exclude, excludeExact].reduce(0) { $0 + ($1?.count ?? 0) }
    }

    var mode: RelayMode {
        if match != nil || exact != nil { return .block }
        if exclude != nil || excludeExact != nil { return .allow }
        return .global
    }

    static func parse(_ text: String, mode: RelayMode) throws -> RelayRules {
        if mode == .global { return RelayRules() }
        var domains = Set<String>()
        var hosts = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let item = line.trimmingCharacters(in: .whitespaces).lowercased()
            if item.isEmpty || item.hasPrefix("#") || item.hasPrefix("regexp:") { continue }
            let exact = item.hasPrefix("full:")
            let name = exact ? String(item.dropFirst(5)) : item
            guard PendingNetRelayConfiguration.validDomain(name) else {
                throw PendingNetRelayConfiguration.Invalid.domain
            }
            if exact { hosts.insert(name) } else { domains.insert(name) }
        }
        guard !domains.isEmpty || !hosts.isEmpty else { throw PendingNetRelayConfiguration.Invalid.domain }
        if mode == .block {
            return RelayRules(match: domains.isEmpty ? nil : domains.sorted(),
                              exact: hosts.isEmpty ? nil : hosts.sorted())
        }

        // A listed domain already excludes itself and all of its subdomains.
        let suffixes = domains.filter { !hasParent(of: $0, in: domains) }.sorted()
        let names = hosts.filter { !domains.contains($0) && !hasParent(of: $0, in: domains) }.sorted()
        return RelayRules(exclude: suffixes.isEmpty ? nil : suffixes,
                          excludeExact: names.isEmpty ? nil : names)
    }

    static func parseCompactWhitelist(_ text: String) throws -> RelayRules {
        var suffixes: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let item = line.trimmingCharacters(in: .whitespaces)
            if item.isEmpty || item.hasPrefix("#") { continue }
            let fields = item.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 3, fields[0] == "DOMAIN-SUFFIX", fields[2] == "DIRECT",
                  PendingNetRelayConfiguration.validDomain(fields[1].lowercased()) else {
                throw PendingNetRelayConfiguration.Invalid.domain
            }
            suffixes.append(fields[1])
        }
        return try parse(suffixes.joined(separator: "\n"), mode: .allow)
    }

    private static func hasParent(of name: String, in domains: Set<String>) -> Bool {
        var suffix = name[...]
        while let dot = suffix.firstIndex(of: ".") {
            suffix = suffix[suffix.index(after: dot)...]
            if domains.contains(String(suffix)) { return true }
        }
        return false
    }
}

extension PendingNetRelayConfiguration {
    var rules: RelayRules { RelayRules(match: domains, exact: exactHosts, exclude: excluded) }

    init(h3: String, h2: String, authorization: String) throws {
        func clean(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        http3 = try Self.endpoint(clean(h3))
        http2 = try Self.endpoint(clean(h2))
        guard http3 != nil || http2 != nil else { throw Invalid.endpoint }
        guard authorization.utf8.allSatisfy({ (32...126).contains($0) }) else { throw Invalid.authorization }
        headers = clean(authorization).map { ["Authorization": $0] } ?? [:]
        displayName = nil
        rawPublicKeys = nil
        domains = nil
        exactHosts = nil
        excluded = nil
        allowToggle = true
    }
}
