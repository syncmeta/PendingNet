import Foundation
import Network
import SwiftUI

@MainActor
final class RelayLatency: ObservableObject {
    enum Result {
        case measuring
        case measured(Int, String)
        case failed
        case unsupported
    }

    @Published private(set) var measuring = false
    @Published private(set) var results: [UUID: Result] = [:]

    func measure(_ nodes: [RelayNode]) async {
        guard !measuring else { return }
        measuring = true
        defer { measuring = false }
        results = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, .measuring) })
        await withTaskGroup(of: (UUID, Result).self) { group in
            for node in nodes {
                group.addTask {
                    (node.id, await Self.probe(node))
                }
            }
            for await (id, result) in group {
                results[id] = result
            }
        }
    }

    private nonisolated static func probe(_ node: RelayNode) async -> Result {
        do {
            if let endpoint = node.http2, let host = endpoint.host {
                let duration = try await PendingNetTCPProbe.handshake(host, endpoint.port ?? 443, 5)
                return .measured(duration, "TCP")
            }
            guard node.rawPublicKeys == nil, let endpoint = node.http3, let host = endpoint.host else {
                return .unsupported
            }
            let duration = try await PendingNetTCPProbe.handshake(
                host, endpoint.port ?? 443, 5, parameters: .quic(alpn: ["h3"])
            )
            return .measured(duration, "QUIC")
        } catch {
            return .failed
        }
    }
}
