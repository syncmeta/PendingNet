import XCTest
@testable import SBTallyCore

final class PendingNetRelayConfigurationTests: XCTestCase {
    typealias Config = PendingNetRelayConfiguration

    private func profile(_ changes: [String: Any] = [:]) throws -> Data {
        var payload: [String: Any] = [
            "PayloadType": "com.apple.relay.managed",
            "Relays": [["HTTP3RelayURL": "https://relay.example:19444/",
                        "HTTP2RelayURL": "https://relay.example:19444/",
                        "AdditionalHTTPHeaderFields": ["Authorization": "Basic test"]]],
            "MatchDomains": ["example.org"], "MatchFQDNs": ["api.example.com"],
            "ExcludedDomains": ["local.example.org"], "UIToggleEnabled": true
        ]
        payload.merge(changes) { _, new in new }
        return try PropertyListSerialization.data(fromPropertyList:
            ["PayloadType": "Configuration", "PayloadContent": [payload]], format: .xml, options: 0)
    }

    func testProfilePreservesAuthAndScope() throws {
        let relay = try Config(profile: profile())
        XCTAssertEqual(relay.http3?.port, 19444)
        XCTAssertEqual(relay.http2, relay.http3)
        XCTAssertEqual(relay.headers, ["Authorization": "Basic test"])
        XCTAssertEqual(relay.rules, RelayRules(match: ["example.org"], exact: ["api.example.com"], exclude: ["local.example.org"]))
        XCTAssertEqual(relay.rules.mode, .block)
    }

    func testUnsupportedOrMalformedScopeRejected() {
        for change: [String: Any] in [["MatchDomains": []], ["MatchDomains": ["bad host"]],
                                     ["MatchFQDNs": 42], ["Relays": []], ["OnDemandRules": []]] {
            XCTAssertThrowsError(try Config(profile: profile(change)))
        }
    }

    func testSingleTransport() throws {
        let relay = try Config(h3: "", h2: " https://relay.example:8443/ ", authorization: "")
        XCTAssertNil(relay.http3)
        XCTAssertEqual(relay.http2?.port, 8443)
        XCTAssertTrue(relay.headers.isEmpty)
    }

    func testBadEndpoints() {
        for url in ["", "http://relay.example", "https://a:b@relay.example", "https://a:0",
                    "https://a:65536", "https://a:", "https://a?token=abc", "https://a#abc", "https://bad host"] {
            XCTAssertThrowsError(try Config(h3: url, h2: "", authorization: ""), url)
        }
        XCTAssertThrowsError(try Config(h3: "https://relay.example", h2: "", authorization: "a\r\nX: b"))
    }

    func testModesNeverCarryStaleRules() throws {
        let text = "EXAMPLE.org\nexample.org\nfull:api.example.net\nregexp:ignored"
        XCTAssertEqual(try RelayRules.parse(text, mode: .block),
                       RelayRules(match: ["example.org"], exact: ["api.example.net"]))
        XCTAssertEqual(try RelayRules.parse(text, mode: .allow),
                       RelayRules(exclude: ["example.org"], excludeExact: ["api.example.net"]))
        XCTAssertEqual(try RelayRules.parse(text, mode: .global), RelayRules())
        XCTAssertThrowsError(try RelayRules.parse("regexp:only", mode: .block))
        XCTAssertThrowsError(try RelayRules.parse("bad..domain", mode: .allow))
    }
}
