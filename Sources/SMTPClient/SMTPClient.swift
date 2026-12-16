import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// An SMTP client for sending email, built on SwiftNIO and supporting
/// macOS and Linux.
///
/// For a single message, use the one-shot convenience:
///
/// ```swift
/// let configuration = SMTPConfiguration(
///     host: "smtp.example.com",
///     credentials: .init(username: "alice", password: "secret")
/// )
/// let email = Email(
///     from: try EmailAddress("alice@example.com", name: "Alice"),
///     to: ["bob@example.com"],
///     subject: "Hello",
///     body: .plain("Hi Bob!")
/// )
/// try await SMTPClient.send(email, configuration: configuration)
/// ```
///
/// To send several messages over one connection, connect explicitly:
///
/// ```swift
/// let client = try await SMTPClient.connect(configuration: configuration)
/// for email in emails {
///     try await client.send(email)
/// }
/// try await client.close()
/// ```
public actor SMTPClient {

    public nonisolated let configuration: SMTPConfiguration
    private let channel: Channel
    private let handler: SMTPChannelHandler
    private var capabilities = SMTPCapabilities()
    /// Keeps concurrent `send`/`close` calls from interleaving their commands.
    private let transactionGate = SerialGate()
    /// Whether the connection is protected by TLS (implicitly or via STARTTLS).
    private var isEncrypted: Bool

    /// Whether the underlying connection is still open.
    public nonisolated var isConnected: Bool {
        channel.isActive
    }

    // MARK: Connecting

    /// Connects to the server, negotiates encryption according to the
    /// configuration, and authenticates if credentials were provided.
    public static func connect(configuration: SMTPConfiguration) async throws -> SMTPClient {
        try configuration.validate()
        let handler = SMTPChannelHandler(commandTimeout: .init(duration: configuration.commandTimeout))
        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.init(duration: configuration.connectionTimeout))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    if configuration.encryption == .tls {
                        let sslContext = try NIOSSLContext(configuration: configuration.makeTLSConfiguration())
                        let sslHandler = try makeSSLHandler(context: sslContext, hostname: configuration.host)
                        try channel.pipeline.syncOperations.addHandler(sslHandler)
                    }
                    try channel.pipeline.syncOperations.addHandler(handler.makeDecoderHandler())
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
        let channel = try await bootstrap.connect(host: configuration.host, port: configuration.port).get()
        let client = SMTPClient(configuration: configuration, channel: channel, handler: handler)
        do {
            try await client.handshake()
        } catch {
            await client.forceClose()
            throw error
        }
        return client
    }

    /// Connects, sends a single email, and closes the connection.
    public static func send(_ email: Email, configuration: SMTPConfiguration) async throws {
        let client = try await connect(configuration: configuration)
        do {
            try await client.send(email)
            try await client.close()
        } catch {
            await client.forceClose()
            throw error
        }
    }

    private init(configuration: SMTPConfiguration, channel: Channel, handler: SMTPChannelHandler) {
        self.configuration = configuration
        self.channel = channel
        self.handler = handler
        self.isEncrypted = configuration.encryption == .tls
    }

    deinit {
        channel.close(promise: nil)
    }

    // MARK: Sending

    /// Sends an email over the open connection.
    ///
    /// The envelope recipients are taken from `to`, `cc` and `bcc`; the
    /// rendered message never contains a `Bcc` header. Concurrent calls on
    /// the same client are safe; the emails are sent one after another.
    ///
    /// - Throws: ``SMTPError/invalidAttachment(filename:reason:)`` or
    ///   ``SMTPError/invalidHeaderName(_:reason:)`` before anything is sent
    ///   if an attachment's content type or content ID, or an additional
    ///   header name, contains characters that are not allowed in a header.
    public func send(_ email: Email) async throws {
        let recipients = email.allRecipients
        guard !recipients.isEmpty else {
            throw SMTPError.missingRecipients
        }
        // Render (and thereby validate) before talking to the server, so an
        // invalid email fails without starting a mail transaction.
        let message = try MessageRenderer(email: email).render()
        // One mail transaction at a time: without this, concurrent calls
        // would mix their MAIL/RCPT/DATA commands.
        await transactionGate.acquire()
        defer {
            transactionGate.release()
        }
        do {
            try await command("MAIL FROM:<\(email.from.address)>", expecting: 250)
            for recipient in recipients {
                do {
                    try await command("RCPT TO:<\(recipient.address)>", expecting: 250, 251)
                } catch SMTPError.unexpectedResponse(let code, let message) {
                    throw SMTPError.recipientRejected(address: recipient.address, code: code, message: message)
                }
            }
            try await command("DATA", expecting: 354)

            var buffer = channel.allocator.buffer(capacity: message.utf8.count + 8)
            buffer.writeString(MIMEEncoding.dotStuffed(message))
            buffer.writeString(".\r\n")
            log(.client, "(message content, \(message.utf8.count) bytes)")
            log(.client, ".")
            let response = try await handler.sendAndReceive(buffer, over: channel)
            log(response)
            guard response.code == 250 else {
                throw SMTPError.unexpectedResponse(code: response.code, message: response.message)
            }
        } catch {
            // Best effort to reset the session so the connection stays usable.
            if channel.isActive {
                _ = try? await command("RSET", expecting: 250)
            }
            throw error
        }
    }

    /// Sends QUIT and closes the connection.
    public func close() async throws {
        // Let an email that is currently being sent finish first.
        await transactionGate.acquire()
        defer {
            transactionGate.release()
        }
        _ = try? await command("QUIT", expecting: 221)
        do {
            try await channel.close().get()
        } catch ChannelError.alreadyClosed {
            // Server closed first after QUIT; nothing left to do.
        } catch NIOSSLError.uncleanShutdown {
            // Some servers (e.g. Office 365) drop the TCP connection after
            // QUIT without sending a TLS close_notify. The SMTP session has
            // already ended cleanly at this point, so this is harmless.
        }
    }

    private func forceClose() async {
        try? await channel.close().get()
    }

    // MARK: Handshake

    private func handshake() async throws {
        let greeting = try await handler.sendAndReceive(nil, over: channel)
        log(greeting)
        guard greeting.code == 220 else {
            throw SMTPError.unexpectedResponse(code: greeting.code, message: greeting.message)
        }
        try await sayHello()

        switch configuration.encryption {
        case .startTLS, .startTLSIfAvailable:
            if capabilities.supportsStartTLS {
                try await command("STARTTLS", expecting: 220)
                try await upgradeToTLS()
                try await sayHello()
            } else if configuration.encryption == .startTLS {
                throw SMTPError.startTLSNotSupported
            }
        case .plaintext, .tls:
            break
        }

        if let credentials = configuration.credentials {
            try configuration.verifyAuthenticationAllowed(isEncrypted: isEncrypted)
            try await authenticate(credentials)
        }
    }

    private func sayHello() async throws {
        let response = try await rawCommand("EHLO \(configuration.clientHostname)")
        if response.code == 250 {
            capabilities = SMTPCapabilities(ehloLines: response.lines)
        } else if [500, 502, 504].contains(response.code) {
            // Very old server that doesn't understand EHLO.
            try await command("HELO \(configuration.clientHostname)", expecting: 250)
            capabilities = SMTPCapabilities()
        } else {
            throw SMTPError.unexpectedResponse(code: response.code, message: response.message)
        }
    }

    private func upgradeToTLS() async throws {
        let sslContext = try NIOSSLContext(configuration: configuration.makeTLSConfiguration())
        let host = configuration.host
        let channel = self.channel
        let handler = self.handler
        try await channel.eventLoop.submit {
            // Anything the server sent after its reply to STARTTLS arrived in
            // plaintext and may have been injected; it must not be carried
            // over into the encrypted session.
            try handler.verifyNoBufferedInput()
            let sslHandler = try Self.makeSSLHandler(context: sslContext, hostname: host)
            try channel.pipeline.syncOperations.addHandler(sslHandler, position: .first)
        }.get()
        isEncrypted = true
        capabilities = SMTPCapabilities()
    }

    private static func makeSSLHandler(context: NIOSSLContext, hostname: String) throws -> NIOSSLClientHandler {
        do {
            return try NIOSSLClientHandler(context: context, serverHostname: hostname)
        } catch {
            // The hostname is not usable for SNI (e.g. an IP address);
            // connect without it.
            return try NIOSSLClientHandler(context: context, serverHostname: nil)
        }
    }

    // MARK: Authentication

    private func authenticate(_ credentials: SMTPConfiguration.Credentials) async throws {
        let mechanism = try credentials.selectMechanism(
            advertised: capabilities.authMechanisms,
            isEncrypted: isEncrypted
        )
        do {
            switch mechanism {
            case .plain:
                let token = Data("\u{00}\(credentials.username)\u{00}\(credentials.password)".utf8)
                    .base64EncodedString()
                try await command("AUTH PLAIN \(token)", logAs: "AUTH PLAIN (credentials redacted)", expecting: 235)
            case .login:
                try await command("AUTH LOGIN", expecting: 334)
                try await command(
                    Data(credentials.username.utf8).base64EncodedString(),
                    logAs: "(username redacted)",
                    expecting: 334
                )
                try await command(
                    Data(credentials.password.utf8).base64EncodedString(),
                    logAs: "(password redacted)",
                    expecting: 235
                )
            case .cramMD5:
                let challengeResponse = try await command("AUTH CRAM-MD5", expecting: 334)
                guard let challenge = Data(base64Encoded: challengeResponse.lines.first ?? "") else {
                    throw SMTPError.malformedResponse(challengeResponse.message)
                }
                let key = SymmetricKey(data: Data(credentials.password.utf8))
                let digest = HMAC<Insecure.MD5>.authenticationCode(for: challenge, using: key)
                let hex = digest.map { MIMEEncoding.hexByte($0).lowercased() }.joined()
                try await command(
                    Data("\(credentials.username) \(hex)".utf8).base64EncodedString(),
                    logAs: "(credentials redacted)",
                    expecting: 235
                )
            }
        } catch SMTPError.unexpectedResponse(let code, let message) {
            throw SMTPError.authenticationFailed(code: code, message: message)
        }
    }

    // MARK: Command plumbing

    @discardableResult
    private func command(_ text: String, logAs redactedText: String? = nil, expecting codes: Int...) async throws -> SMTPResponse {
        let response = try await rawCommand(text, logAs: redactedText)
        guard codes.contains(response.code) else {
            throw SMTPError.unexpectedResponse(code: response.code, message: response.message)
        }
        return response
    }

    private func rawCommand(_ text: String, logAs redactedText: String? = nil) async throws -> SMTPResponse {
        log(.client, redactedText ?? text)
        let buffer = channel.allocator.buffer(string: text + "\r\n")
        let response = try await handler.sendAndReceive(buffer, over: channel)
        log(response)
        return response
    }

    // MARK: Logging

    private nonisolated func log(_ direction: SMTPLogEntry.Direction, _ text: String) {
        configuration.logHandler?(SMTPLogEntry(direction: direction, text: text))
    }

    /// Logs a server reply, reconstructing the wire format of multi-line replies.
    private nonisolated func log(_ response: SMTPResponse) {
        let lines = response.lines.isEmpty ? [""] : response.lines
        for (index, line) in lines.enumerated() {
            let separator = index == lines.count - 1 ? " " : "-"
            log(.server, "\(response.code)\(separator)\(line)")
        }
    }
}

extension TimeAmount {
    /// The longest representable timeout (about 146 years). Well below
    /// `Int64.max` so that adding it to the current time cannot overflow.
    static let maximumTimeout = TimeAmount.nanoseconds(Int64.max / 2)

    /// Converts a `Duration`, clamping it to `0...maximumTimeout` instead of
    /// trapping on overflow (e.g. for a timeout meant to be "infinite").
    init(duration: Duration) {
        let components = duration.components
        let (whole, wholeOverflowed) = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let (total, totalOverflowed) = whole.addingReportingOverflow(components.attoseconds / 1_000_000_000)
        if wholeOverflowed || totalOverflowed {
            self = components.seconds < 0 ? .nanoseconds(0) : Self.maximumTimeout
        } else {
            self = .nanoseconds(min(max(total, 0), Self.maximumTimeout.nanoseconds))
        }
    }
}
