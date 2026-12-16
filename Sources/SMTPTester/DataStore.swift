import Foundation
import Observation
import SMTPClient

/// Holds the configured servers and composed messages, persists them as JSON
/// in Application Support, and performs the actual sending.
@Observable
final class DataStore {

    var servers: [SMTPServer] = [] {
        didSet { save(servers, to: serversURL) }
    }

    var messages: [Message] = [] {
        didSet { save(messages, to: messagesURL) }
    }

    private let serversURL: URL
    private let messagesURL: URL

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SMTPTester", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        serversURL = directory.appendingPathComponent("servers.json")
        messagesURL = directory.appendingPathComponent("messages.json")
        servers = load([SMTPServer].self, from: serversURL) ?? []
        messages = load([Message].self, from: messagesURL) ?? []

        // A message that was mid-send when the app quit can never complete.
        for index in messages.indices where messages[index].status == .sending {
            messages[index].status = .failed
            messages[index].errorDescription = "The app quit while the message was being sent."
        }
    }

    // MARK: Messages

    /// Creates a new draft, prefilling the sender and server from the most
    /// recent message so repeated test sends need less typing.
    @discardableResult
    func newMessage() -> Message {
        var message = Message()
        if let latest = messages.first {
            message.from = latest.from
            message.serverID = latest.serverID
        }
        if message.serverID == nil {
            message.serverID = servers.first?.id
        }
        messages.insert(message, at: 0)
        return message
    }

    @discardableResult
    func duplicate(_ message: Message) -> Message {
        var copy = message
        copy.id = UUID()
        copy.status = .draft
        copy.date = Date()
        copy.transactionLog = []
        copy.errorDescription = nil
        messages.insert(copy, at: 0)
        return copy
    }

    func deleteMessage(id: UUID) {
        messages.removeAll { $0.id == id }
    }

    // MARK: Servers

    @discardableResult
    func newServer() -> SMTPServer {
        let server = SMTPServer()
        servers.append(server)
        return server
    }

    func deleteServer(id: UUID) {
        Keychain.deletePassword(for: id)
        servers.removeAll { $0.id == id }
    }

    // MARK: Sending

    func send(messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].isEditable else {
            return
        }
        guard let server = servers.first(where: { $0.id == messages[index].serverID }) else {
            messages[index].status = .failed
            messages[index].errorDescription = "No SMTP server selected. Configure one in Preferences."
            return
        }
        guard let sender = AddressParser.address(messages[index].from) else {
            messages[index].status = .failed
            messages[index].errorDescription = "The From field does not contain a valid address."
            return
        }

        let email = Email(
            from: sender,
            to: AddressParser.addressList(messages[index].to),
            cc: AddressParser.addressList(messages[index].cc),
            subject: messages[index].subject,
            body: .plain(messages[index].body)
        )

        var configuration = SMTPConfiguration(
            host: server.host,
            port: server.port,
            encryption: server.encryption.smtpValue
        )
        if !server.username.isEmpty {
            configuration.credentials = .init(
                username: server.username,
                password: Keychain.password(for: server.id) ?? ""
            )
        }
        configuration.allowUntrustedCertificates = server.allowUntrustedCertificates
        // Sending credentials unencrypted is only acceptable when the user
        // explicitly chose "None (plaintext)", not as a silent fallback.
        configuration.allowPlaintextAuthentication = server.encryption == .plaintext
        configuration.logHandler = { entry in
            Task { @MainActor in
                self.appendLogLine(TransactionLogLine(entry: entry), to: messageID)
            }
        }

        messages[index].status = .sending
        messages[index].transactionLog = []
        messages[index].errorDescription = nil
        messages[index].date = Date()

        Task {
            do {
                try await SMTPClient.send(email, configuration: configuration)
                self.update(messageID) { message in
                    message.status = .sent
                    message.date = Date()
                }
            } catch {
                self.update(messageID) { message in
                    message.status = .failed
                    message.errorDescription = String(describing: error)
                }
            }
        }
    }

    private func appendLogLine(_ line: TransactionLogLine, to messageID: UUID) {
        update(messageID) { message in
            message.transactionLog.append(line)
        }
    }

    private func update(_ messageID: UUID, _ change: (inout Message) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&messages[index])
    }

    // MARK: Persistence

    private func save<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}
