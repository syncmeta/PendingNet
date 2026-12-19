import Foundation
import Network

enum RelaySubscription {
    struct Entry {
        let name: String
        let configuration: PendingNetRelayConfiguration
    }

    enum Failure: LocalizedError {
        case invalidLink(Int)
        case invalidResponse(Int)
        case invalidProfile(Int)
        case includesPolicy(Int)
        case pinnedEndpoint(Int)
        case count

        var errorDescription: String? {
            switch self {
            case .invalidLink(let line): return "第 \(line) 行需要 PendingNet 节点链接或 HTTPS Relay 订阅链接。"
            case .invalidResponse(let line): return "第 \(line) 行的订阅无法下载，请检查链接和网络。"
            case .invalidProfile(let line): return "第 \(line) 行未返回有效的 Apple Network Relay 描述文件。"
            case .includesPolicy(let line): return "第 \(line) 行的订阅包含连接策略。请选择节点订阅，或通过描述文件导入来保留这些规则。"
            case .pinnedEndpoint(let line): return "第 \(line) 行的 PendingNet 节点链接需要 IP 地址和服务器公钥。"
            case .count: return "请粘贴 1 至 20 条订阅链接，一行一条。"
            }
        }
    }

    private static let maximumSize = 2_000_000

    static func load(_ text: String, using session: URLSession? = nil) async throws -> [Entry] {
        let links = try text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .enumerated()
            .compactMap { offset, rawLine -> (Int, URL)? in
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { return nil }
                guard let url = URL(string: line, encodingInvalidCharacters: false),
                      let scheme = url.scheme?.lowercased(), ["https", "pendingnet"].contains(scheme),
                      let host = url.host, !host.isEmpty,
                      url.user == nil, url.password == nil, url.fragment == nil,
                      (1...65535).contains(url.port ?? 443) else { throw Failure.invalidLink(offset + 1) }
                return (offset + 1, url)
            }
        guard (1...20).contains(links.count) else { throw Failure.count }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let client = session ?? URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
        defer { if session == nil { client.finishTasksAndInvalidate() } }

        var entries: [Entry] = []
        var seen = Set<URL>()
        for (line, url) in links where seen.insert(url).inserted {
            let offline = url.scheme?.lowercased() == "pendingnet"
            let data = if offline {
                try embeddedProfile(url, line: line)
            } else {
                try await download(url, line: line, client: client)
            }
            guard let config = try? PendingNetRelayConfiguration(profile: data) else {
                throw Failure.invalidProfile(line)
            }
            guard config.rules.count == 0, config.allowToggle else {
                throw Failure.includesPolicy(line)
            }
            if offline {
                let endpoints = [config.http2, config.http3].compactMap { $0 }
                guard config.rawPublicKeys != nil, endpoints.allSatisfy(isIPAddress) else {
                    throw Failure.pinnedEndpoint(line)
                }
            }
            entries.append(Entry(name: config.displayName ?? "", configuration: config))
        }
        return entries
    }

    private static func isIPAddress(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        let address = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return IPv4Address(address) != nil || IPv6Address(address) != nil
    }

    private static func embeddedProfile(_ url: URL, line: Int) throws -> Data {
        guard url.host == "relay", url.port == nil, url.path.isEmpty,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1, items[0].name == "config", let encoded = items[0].value,
              (1...32_768).contains(encoded.utf8.count),
              encoded.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                                      || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw Failure.invalidLink(line)
        }
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: padded) else { throw Failure.invalidLink(line) }
        return data
    }

    private static func download(_ url: URL, line: Int, client: URLSession) async throws -> Data {
        do {
            let (bytes, response) = try await client.bytes(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.expectedContentLength <= maximumSize else { throw Failure.invalidResponse(line) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumSize else { throw Failure.invalidResponse(line) }
                data.append(byte)
            }
            return data
        } catch {
            try Task.checkCancellation()
            throw Failure.invalidResponse(line)
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let origin = task.originalRequest?.url
            guard let url = request.url, url.scheme?.lowercased() == "https",
                  url.host?.lowercased() == origin?.host?.lowercased(),
                  (url.port ?? 443) == (origin?.port ?? 443),
                  url.user == nil, url.password == nil, url.fragment == nil else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
}
