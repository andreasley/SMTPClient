import Foundation
import SMTPClient

/// A configured SMTP server.
///
/// The account password is deliberately not part of this value: it is stored
/// in the macOS Keychain, keyed by ``id`` (see ``Keychain``).
nonisolated struct SMTPServer: Identifiable, Codable, Hashable {

    enum EncryptionMode: String, Codable, CaseIterable, Identifiable {
        case plaintext
        case tls
        case startTLS
        case startTLSIfAvailable

        var id: Self { self }

        var label: String {
            switch self {
            case .plaintext: return "None (plaintext)"
            case .tls: return "TLS"
            case .startTLS: return "STARTTLS (required)"
            case .startTLSIfAvailable: return "STARTTLS (if available)"
            }
        }

        var smtpValue: SMTPConfiguration.Encryption {
            switch self {
            case .plaintext: return .plaintext
            case .tls: return .tls
            case .startTLS: return .startTLS
            case .startTLSIfAvailable: return .startTLSIfAvailable
            }
        }
    }

    var id = UUID()
    var name = "New Server"
    var host = ""
    var port = 587
    var encryption = EncryptionMode.startTLS
    var username = ""
    var allowUntrustedCertificates = false
}

nonisolated enum MessageStatus: String, Codable {
    case draft
    case sending
    case sent
    case failed
}

/// One line of the SMTP conversation, persisted with the message it belongs to.
nonisolated struct TransactionLogLine: Identifiable, Codable, Hashable {
    var id = UUID()
    var isFromClient: Bool
    var text: String
    var timestamp: Date

    init(entry: SMTPLogEntry) {
        self.isFromClient = entry.direction == .client
        self.text = entry.text
        self.timestamp = entry.timestamp
    }
}

/// An email message composed in the tester, editable until it has been sent.
nonisolated struct Message: Identifiable, Codable, Hashable {
    var id = UUID()
    var serverID: UUID?
    var from = ""
    var to = ""
    var cc = ""
    var subject = ""
    var body = ""
    var status = MessageStatus.draft
    var date = Date()
    var transactionLog: [TransactionLogLine] = []
    var errorDescription: String?

    var isEditable: Bool {
        status == .draft || status == .failed
    }
}

// MARK: Address parsing

nonisolated enum AddressParser {

    /// Parses a comma-separated list of addresses, each either bare
    /// (`alice@example.com`) or with a display name (`Alice <alice@example.com>`).
    static func addressList(_ string: String) -> [EmailAddress] {
        string.split(separator: ",").compactMap { address(String($0)) }
    }

    static func address(_ string: String) -> EmailAddress? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let open = trimmed.firstIndex(of: "<"),
           let close = trimmed.lastIndex(of: ">"),
           open < close {
            let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            let bare = trimmed[trimmed.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            guard !bare.isEmpty else { return nil }
            return try? EmailAddress(bare, name: name.isEmpty ? nil : name)
        }
        return try? EmailAddress(trimmed)
    }
}
