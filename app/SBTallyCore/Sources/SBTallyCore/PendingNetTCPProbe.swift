import Foundation
import Network

public enum PendingNetLatencyError: Error, Equatable {
    /// 记录里的地址读不出来，连测点都定不了。
    case unresolvableAddress
    /// 超过等待上限还没握上手。
    case timedOut
    /// 出站代理没有完成 HTTPS 测试。
    case proxyTestFailed
}

/// 真正的 TCP 握手计时。放在类外面：它不碰任何主线程状态，也不该被主线程隔离。
public enum PendingNetTCPProbe {
    /// 一次 TCP 连接建立所花的时间，毫秒。
    ///
    /// 这里必须服从系统当前路由。不能用 `prohibitedInterfaceTypes = [.other]`
    /// 排除 TUN：VPN 已接管默认路由时 Network.framework 不会因此自动改走物理
    /// 网卡，只会直接报 `ENETDOWN`，于是连接状态下所有 VPS 都显示「不通」。
    /// sing-box 已把自己的服务器端点排除在代理回环之外；系统代理模式下
    /// NWConnection 也不会套用 HTTP 代理，因此直接按当前路由握手即可。
    public static func handshake(_ host: String, _ port: Int, _ timeout: TimeInterval) async throws -> Int {
        try await handshake(host, port, timeout, parameters: NWParameters(tls: nil, tcp: NWProtocolTCP.Options()))
    }

    static func handshake(_ host: String, _ port: Int, _ timeout: TimeInterval, parameters: NWParameters) async throws -> Int {
        guard let rawPort = UInt16(exactly: port),
              let endpointPort = NWEndpoint.Port(rawValue: rawPort) else {
            throw PendingNetLatencyError.unresolvableAddress
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: endpointPort,
            using: parameters
        )
        let queue = DispatchQueue(label: "com.pendingname.pendingnet.latency.\(UUID().uuidString)")
        let started = DispatchTime.now()

        return try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeGate()
            @Sendable func settle(_ result: Result<Int, Error>) {
                guard gate.close() else { return }
                connection.cancel()
                continuation.resume(with: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let elapsed = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
                    settle(.success(Int(elapsed)))
                case .failed(let error):
                    settle(.failure(error))
                case .waiting(let error):
                    // `.waiting` 表示这条路现在走不通（被拒、没有路由）。当成
                    // 失败报出来，不然界面会一直转圈到超时为止。
                    settle(.failure(error))
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                settle(.failure(PendingNetLatencyError.timedOut))
            }
            connection.start(queue: queue)
        }
    }

    /// continuation 只能 resume 一次；超时和状态回调可能同时到。
    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var closed = false

        /// 第一次调用返回 true，之后都返回 false。
        func close() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if closed { return false }
            closed = true
            return true
        }
    }
}
