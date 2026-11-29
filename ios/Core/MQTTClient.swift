import Foundation
import Network

/// A small MQTT connection: connects, logs in, subscribes, delivers messages, publishes, keeps itself alive and reconnects.
/// Plain TCP (no TLS): meant for a broker on your own home network.
@MainActor
final class MQTTClient {
    struct Configuration: Equatable, Sendable {
        var host: String
        var port: UInt16
        var username: String?
        var password: String?
        var clientID: String
    }

    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)
    }

    private(set) var state: State = .disconnected {
        didSet { if state != oldValue { onState?(state) } }
    }
    var onState: ((State) -> Void)?
    var onMessage: ((String, Data) -> Void)?

    private let configuration: Configuration
    private var connection: NWConnection?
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

    func publish(_ topic: String, _ payload: String) {
        guard state == .connected else { return }
        send(MQTT.publish(topic: topic, payload: Data(payload.utf8)))
    }

    // MARK: Connection handling

    private func open() {
        close()
        guard let port = NWEndpoint.Port(rawValue: configuration.port) else { state = .failed("Invalid port."); return }
        state = .connecting
        generation += 1
        let current = generation
        parser = MQTT.Parser()
        let connection = NWConnection(host: NWEndpoint.Host(configuration.host), port: port, using: .tcp)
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
            fail("Cannot reach the broker (\(error.localizedDescription)).")
        default:
            break
        }
    }

    private func receive(on connection: NWConnection, generation current: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                if let data, !data.isEmpty { self.lastHeard = Date(); self.process(data) }
                if error != nil || isComplete { self.fail("The broker closed the connection."); return }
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

    private func send(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }
}
