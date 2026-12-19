import Foundation
import Security

/// Short-lived codes that let Grok, or another MCP client, connect to the signed-in books.
enum GrokPairing {
    static let mcpURL = "https://bills-balance-mcp.kyleplathe.workers.dev/mcp"
    static let lifetime: TimeInterval = 10 * 60
    /// Unambiguous uppercase letters and digits. Hyphens and spaces are ignored when the code is typed.
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let length = 8

    struct IssuedCode: Equatable {
        var code: String
        var expiresAt: Date
    }

    static func makeCode() -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    static func normalize(_ raw: String) -> String {
        raw.uppercased().filter { alphabet.contains($0) }
    }

    static func isWellFormed(_ raw: String) -> Bool {
        normalize(raw).count == length
    }

    static func display(_ code: String) -> String {
        let clean = normalize(code)
        guard clean.count == length else { return clean }
        let split = clean.index(clean.startIndex, offsetBy: 4)
        return "\(clean[..<split])-\(clean[split...])"
    }
}
