import XCTest
@testable import MyDiffuser

final class CertificateFingerprintTests: XCTestCase {
    func testSHA256IsFormattedLikeOpenSSL() {
        // SHA-256("abc"), a standard test vector
        XCTAssertEqual(CertificateFingerprint.sha256(of: Data("abc".utf8)),
                       "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD")
    }

    func testNormalizingAcceptsCommonWaysOfWritingAFingerprint() {
        let canonical = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"
        XCTAssertEqual(CertificateFingerprint.normalized(canonical), canonical)
        XCTAssertEqual(CertificateFingerprint.normalized(canonical.lowercased()), canonical)
        XCTAssertEqual(CertificateFingerprint.normalized(canonical.replacingOccurrences(of: ":", with: "")), canonical)
        XCTAssertEqual(CertificateFingerprint.normalized(canonical.replacingOccurrences(of: ":", with: " ")), canonical)
    }

    func testNormalizingRejectsAnythingThatIsNotAFingerprint() {
        XCTAssertNil(CertificateFingerprint.normalized(""))
        XCTAssertNil(CertificateFingerprint.normalized("BA:78:16"))                                         // too short
        XCTAssertNil(CertificateFingerprint.normalized(String(repeating: "ZZ", count: 32)))                  // right length, not hex
        XCTAssertNil(CertificateFingerprint.normalized(String(repeating: "AA", count: 33)))                  // too long
    }
}

@MainActor
final class TLSSettingsTests: XCTestCase {
    private let pin = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"

    func testTrustedCertificateBelongsToOneBrokerAddress() {
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }
        wifi.save(host: "broker-one.invalid", port: "8883", username: "u", password: "p", useTLS: true)
        XCTAssertTrue(wifi.useTLS)
        wifi.trust(fingerprint: pin.lowercased().replacingOccurrences(of: ":", with: ""))
        XCTAssertEqual(wifi.pinnedFingerprint, pin, "the pin is stored in the standard form")

        wifi.save(host: "broker-one.invalid", port: "8883", username: "u", password: "", useTLS: true)
        XCTAssertEqual(wifi.pinnedFingerprint, pin, "saving the same address keeps the pin")

        wifi.save(host: "broker-two.invalid", port: "8883", username: "u", password: "", useTLS: true)
        XCTAssertNil(wifi.pinnedFingerprint, "a new address must not inherit trust from the old one")
    }

    func testForgettingTheCertificateAndTheSettings() {
        let wifi = WiFiController()
        wifi.save(host: "broker-one.invalid", port: "8883", username: "u", password: "p", useTLS: true)
        wifi.trust(fingerprint: pin)
        wifi.forgetTrustedCertificate()
        XCTAssertNil(wifi.pinnedFingerprint)
        XCTAssertTrue(wifi.useTLS, "forgetting the certificate keeps encryption on")
        wifi.forgetSettings()
        XCTAssertFalse(wifi.useTLS)
        XCTAssertNil(wifi.pinnedFingerprint)
    }

    func testAnInvalidFingerprintIsNotSaved() {
        let wifi = WiFiController()
        defer { wifi.forgetSettings() }
        wifi.save(host: "broker-one.invalid", port: "8883", username: "u", password: "p", useTLS: true)
        wifi.trust(fingerprint: "not a fingerprint")
        XCTAssertNil(wifi.pinnedFingerprint)
    }
}

/// Connects the app's real MQTT client to a local TLS stand-in broker (tools/mqtt_tls_standin.py) made with tools/make-broker-cert.sh.
/// Skipped unless TEST_RUNNER_AROMA_TLS_PORT and TEST_RUNNER_AROMA_TLS_FINGERPRINT are set (the host defaults to 127.0.0.1).
@MainActor
final class TLSConnectionTests: XCTestCase {
    private var host = "127.0.0.1"
    private var port: UInt16 = 0
    private var fingerprint = ""

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let p = env["AROMA_TLS_PORT"].flatMap(UInt16.init), let f = env["AROMA_TLS_FINGERPRINT"] else {
            throw XCTSkip("No TLS stand-in broker in the environment; skipping.")
        }
        port = p; fingerprint = f; host = env["AROMA_TLS_HOST"] ?? "127.0.0.1"
    }

    private func client(_ security: MQTTClient.Security, port override: UInt16? = nil) -> MQTTClient {
        MQTTClient(.init(host: host, port: override ?? port, username: "test", password: "test", clientID: "tls-test-" + UUID().uuidString.prefix(6), security: security))
    }

    private func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        return condition()
    }

    func testACertificateThePhoneDoesNotKnowStopsAndShowsItsFingerprint() async {
        let c = client(.tls(pinnedFingerprint: nil)); defer { c.disconnect() }
        c.connect()
        let stopped = await wait(10) { if case .needsTrust = c.state { return true }; return false }
        XCTAssertTrue(stopped, "an unrecognized certificate must stop in needsTrust, not connect (state: \(c.state))")
        XCTAssertEqual(c.state, .needsTrust(fingerprint: fingerprint), "the fingerprint shown must be the certificate's real one")
    }

    func testThePinnedCertificateConnects() async {
        let c = client(.tls(pinnedFingerprint: fingerprint)); defer { c.disconnect() }
        c.connect()
        let connected = await wait(10) { c.state == .connected }
        XCTAssertTrue(connected, "a pinned certificate that matches must connect (state: \(c.state))")
    }

    func testAWrongPinNeverConnects() async {
        let wrong = String(repeating: "00:", count: 31) + "00"
        let c = client(.tls(pinnedFingerprint: wrong)); defer { c.disconnect() }
        c.connect()
        let refused = await wait(10) { if case .failed(let m) = c.state { return m.contains("not the one you trusted") }; return false }
        XCTAssertTrue(refused, "a certificate that does not match the pin must be refused with a clear message (state: \(c.state))")
        XCTAssertNotEqual(c.state, .connected)
    }

    func testPlainTextAgainstAnEncryptedPortNeverConnects() async {
        let c = client(.plain); defer { c.disconnect() }
        c.connect()
        let connected = await wait(4) { c.state == .connected }
        XCTAssertFalse(connected, "a plain client must not get a session from a TLS-only port")
    }

    // MARK: A certificate the phone already trusts (needs TEST_RUNNER_AROMA_TLS_TRUSTED_PORT: a broker whose certificate is signed by a CA the phone trusts, for 127.0.0.1 only)

    private func trustedPort() throws -> UInt16 {
        guard let p = ProcessInfo.processInfo.environment["AROMA_TLS_TRUSTED_PORT"].flatMap(UInt16.init) else {
            throw XCTSkip("No broker with a trusted certificate in the environment; skipping.")
        }
        return p
    }

    func testACertificateThePhoneTrustsConnectsWithoutAnyPin() async throws {
        let c = client(.tls(pinnedFingerprint: nil), port: try trustedPort()); defer { c.disconnect() }
        c.connect()
        let connected = await wait(10) { c.state == .connected }
        XCTAssertTrue(connected, "a certificate the phone trusts, for this address, must connect with no pin (state: \(c.state))")
    }

    func testTheNameInTheCertificateMustMatchTheAddress() async throws {
        let c = MQTTClient(.init(host: "localhost", port: try trustedPort(), username: "t", password: "t", clientID: "tls-name-test", security: .tls(pinnedFingerprint: nil)))
        defer { c.disconnect() }
        c.connect()                                                    // the certificate is for 127.0.0.1, not for "localhost"
        let stopped = await wait(10) { if case .needsTrust = c.state { return true }; return false }
        XCTAssertTrue(stopped, "a trusted certificate for a different name must not be accepted silently (state: \(c.state))")
    }
}
