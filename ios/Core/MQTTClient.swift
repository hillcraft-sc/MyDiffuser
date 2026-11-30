import Foundation
import Network

/// A small MQTT connection: connects, logs in, subscribes, delivers messages, publishes, keeps itself alive and reconnects.
/// Plain TCP, or TLS (encrypted) when `security` asks for it. With TLS it accepts a certificate your phone trusts, or exactly the one
/// whose fingerprint you pinned; a certificate it does not recognize stops the connection in `.needsTrust` so you can look at it.
@MainActor
final class MQTTClient {
    struct Configuration: Equatable, Sendable {
        var host: String
        var port: UInt16
        var username: String?
        var password: String?
        var clientID: String
        var security: Security = .plain
    }

    enum Security: Equatable, Sendable {
        case plain
        /// `pinnedFingerprint`: accept only the certificate with this SHA-256 fingerprint. nil: accept only a certificate the phone trusts.
        case tls(pinnedFingerprint: String?)
    }

    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)
        /// The broker's certificate is not one the phone trusts and not one you pinned. Shown so you can confirm its fingerprint.
        case needsTrust(fingerprint: String)
    }

    private(set) var state: State = .disconnected {
        didSet { if state != oldValue { onState?(state) } }
    }
    var onState: ((State) -> Void)?
    var onMessage: ((String, Data) -> Void)?

    private let configuration: Configuration
    private var connection: NWConnection?
    private var certificate = ObservedCertificate()
    private var parser = MQTT.Parser()
    private var filters: [String] = []
    private var wantsConnection = false
    private var generation = 0                       // callbacks from an older connection are ignored
    private var lastHeard = Date()
    private var keepAliveTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private let keepAlive: UInt16 = 30

    init(_ configuration: Configuration) { self.configuration = configuration }

    // MARK: Using it

    func connect() {
        wantsConnection = true
        open()
    }

    func disconnect() {
        wantsConnection = false
        retryTask?.cancel()
        if state == .connected { send(MQTT.disconnect) }
        close()
        state = .disconnected
    }

    func subscribe(_ newFilters: [String]) {
        filters = newFilters
        if state == .connected, !filters.isEmpty { send(MQTT.subscribe(packetID: 1, filters: filters)) }
    }

    func publish(_ topic: String, _ payload: String, retain: Bool = false) {
        guard state == .connected else { return }
        send(MQTT.publish(topic: topic, payload: Data(payload.utf8), retain: retain))
    }

    // MARK: Connection handling

    private func open() {
        close()
        guard let port = NWEndpoint.Port(rawValue: configuration.port) else { state = .failed("Invalid port."); return }
        state = .connecting
        generation += 1
        let current = generation
        parser = MQTT.Parser()
        certificate = ObservedCertificate()
        let parameters = Self.parameters(for: configuration.security, host: configuration.host, certificate: certificate)
        let connection = NWConnection(host: NWEndpoint.Host(configuration.host), port: port, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in self?.handle(newState, generation: current) }
        }
        connection.start(queue: .main)
        receive(on: connection, generation: current)
    }

    private func close() {
        keepAliveTask?.cancel(); keepAliveTask = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        generation += 1
    }

    private func handle(_ newState: NWConnection.State, generation current: Int) {
        guard current == generation else { return }
        switch newState {
        case .ready:
            send(MQTT.connect(clientID: configuration.clientID, username: configuration.username,
                              password: configuration.password, keepAlive: keepAlive))
        case .failed(let error), .waiting(let error):
            connectionLost("Cannot reach the broker (\(error.localizedDescription)).")
        default:
            break
        }
    }

    private func receive(on connection: NWConnection, generation current: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                if let data, !data.isEmpty { self.lastHeard = Date(); self.process(data) }
                if error != nil || isComplete { self.connectionLost("The broker closed the connection."); return }
                if let live = self.connection { self.receive(on: live, generation: current) }
            }
        }
    }

    private func process(_ data: Data) {
        for packet in parser.feed(data) {
            switch packet {
            case .connectAck(let code):
                if code == 0 {
                    state = .connected
                    if !filters.isEmpty { send(MQTT.subscribe(packetID: 1, filters: filters)) }
                    startKeepAlive()
                } else {
                    let reason = (code == 4 || code == 5) ? "The broker refused the username or password." : "The broker refused the connection (code \(code))."
                    fail(reason, retryAfter: 20)
                    return
                }
            case .publish(let topic, let payload, _, _):
                onMessage?(topic, payload)
            default:
                break
            }
        }
    }

    private func startKeepAlive() {
        keepAliveTask?.cancel()
        lastHeard = Date()
        keepAliveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                if Date().timeIntervalSince(self.lastHeard) > Double(self.keepAlive) * 2 { self.fail("The broker stopped answering."); return }
                self.send(MQTT.pingRequest)
            }
        }
    }

    /// The connection ended. If it ended because we rejected the broker's certificate, say that instead of the generic reason.
    private func connectionLost(_ fallback: String) {
        if case .tls(let pinned) = configuration.security, let seen = certificate.rejectedFingerprint {
            if pinned == nil {
                close()
                state = .needsTrust(fingerprint: seen)
            } else {
                fail("The broker's certificate is not the one you trusted. If you replaced it on purpose, forget the trusted certificate in Settings and trust the new one.", retryAfter: 30)
            }
            return
        }
        fail(fallback)
    }

    private func fail(_ message: String, retryAfter: Double = 4) {
        close()
        state = .failed(message)
        guard wantsConnection else { return }
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(retryAfter))
            guard let self, !Task.isCancelled, self.wantsConnection else { return }
            self.open()
        }
    }

    // MARK: TLS

    /// What the certificate check saw, written from the system's verification queue and read on the main actor.
    final class ObservedCertificate: @unchecked Sendable {
        private let lock = NSLock()
        private var rejected: String?
        func reject(_ fingerprint: String) { lock.lock(); rejected = fingerprint; lock.unlock() }
        var rejectedFingerprint: String? { lock.lock(); defer { lock.unlock() }; return rejected }
    }

    /// Not main-actor: the system calls the certificate check on its own queue, and a main-actor closure would crash there.
    private nonisolated static func parameters(for security: Security, host: String, certificate: ObservedCertificate) -> NWParameters {
        guard case .tls(let pinned) = security else { return .tcp }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(secTrust) as? [SecCertificate])?.first else { complete(false); return }
            let fingerprint = CertificateFingerprint.sha256(of: SecCertificateCopyData(leaf) as Data)
            let accepted: Bool
            if let pinned {
                accepted = fingerprint == pinned                                  // a pinned certificate is accepted only if it matches exactly
            } else {
                SecTrustSetPolicies(secTrust, SecPolicyCreateSSL(true, host as CFString))   // otherwise the normal check, including the name
                accepted = SecTrustEvaluateWithError(secTrust, nil)
            }
            if !accepted { certificate.reject(fingerprint) }
            complete(accepted)
        }, DispatchQueue(label: "mqtt.tls.verify"))
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    private func send(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }
}
