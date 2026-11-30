import Foundation

/// Broker settings packed into a link (and so a QR code), so another phone can be set up without typing them:
/// `mydiffuser://setup?v=1&host=…&port=…&tls=1&user=…[&pw=…][&pin=…]`.
/// The password is only there if the person sharing chose to include it. A link is strict about what it accepts: a link is something
/// anyone can send you, so nothing in it is applied without the person confirming it on screen.
struct SetupLink: Equatable, Sendable, Identifiable {
    static let scheme = "mydiffuser"
    static let action = "setup"
    static let version = "1"

    var host: String
    var port: Int
    var useTLS: Bool
    var username: String
    var password: String?                  // nil: not included, the person types it
    var pinnedFingerprint: String?         // the self-made certificate to trust (already shown to and confirmed by the sharer)

    var id: String { "\(host):\(port):\(username)" }

    init(host: String, port: Int, useTLS: Bool, username: String, password: String? = nil, pinnedFingerprint: String? = nil) {
        self.host = host; self.port = port; self.useTLS = useTLS; self.username = username
        self.password = password; self.pinnedFingerprint = pinnedFingerprint
    }

    var url: URL {
        var pairs = [("v", Self.version), ("host", host), ("port", String(port)), ("tls", useTLS ? "1" : "0"), ("user", username)]
        if let password, !password.isEmpty { pairs.append(("pw", password)) }
        if let pinnedFingerprint { pairs.append(("pin", pinnedFingerprint)) }
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = Self.action
        c.percentEncodedQuery = pairs.map { "\($0.0)=\(Self.encodeValue($0.1))" }.joined(separator: "&")
        return c.url ?? URL(string: "\(Self.scheme)://\(Self.action)")!
    }

    /// nil unless this is a well-formed setup link. Anything odd (another scheme or action, a bad port, a host that could be a trick) is refused.
    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.action,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var values: [String: String] = [:]
        for item in comps.percentEncodedQueryItems ?? [] {
            guard let value = item.value, values[item.name] == nil else { return nil }                 // a repeated name is refused
            values[item.name] = Self.decodeValue(value)
        }
        guard values["v"] == Self.version,
              let host = values["host"], Self.isPlausibleHost(host),
              let user = values["user"], !user.isEmpty, user.count <= 128
        else { return nil }
        let tls = values["tls"] == "1"
        guard values["tls"] == "0" || values["tls"] == "1" else { return nil }
        let port: Int
        if let text = values["port"] { guard let p = Int(text), (1...65535).contains(p) else { return nil }; port = p } else { port = tls ? 8883 : 1883 }
        var password: String?
        if let pw = values["pw"] { guard !pw.isEmpty, pw.count <= 256 else { return nil }; password = pw }
        var pin: String?
        if let raw = values["pin"] { guard let normalized = CertificateFingerprint.normalized(raw) else { return nil }; pin = normalized }
        self.init(host: host, port: port, useTLS: tls, username: user, password: password, pinnedFingerprint: pin)
    }

    /// Letters, digits, dots and dashes only: no slashes, spaces, colons or `@`, which could make an address read as something else.
    static func isPlausibleHost(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 253 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    // Percent-encoding that leaves nothing ambiguous inside a query value (the default leaves `&`, `=`, `+` alone).
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func encodeValue(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text }
    private static func decodeValue(_ text: String) -> String { text.removingPercentEncoding ?? text }
}
