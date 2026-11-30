import CryptoKit
import Foundation

/// The SHA-256 fingerprint of a certificate: how you recognize one you made yourself.
/// Written the way `openssl x509 -fingerprint -sha256` prints it: uppercase hex pairs separated by colons.
enum CertificateFingerprint {
    static func sha256(of certificate: Data) -> String {
        SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Accepts a fingerprint in any case, with or without colons, spaces or dashes; nil if it is not 32 bytes of hex.
    static func normalized(_ text: String) -> String? {
        let hex = text.uppercased().filter { !": -".contains($0) }
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        var pairs: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            pairs.append(String(hex[index..<next]))
            index = next
        }
        return pairs.joined(separator: ":")
    }
}
