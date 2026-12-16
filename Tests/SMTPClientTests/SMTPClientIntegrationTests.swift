import Foundation
import Testing
@testable import SMTPClient

/// End-to-end tests of ``SMTPClient`` against ``FakeSMTPServer`` over real
/// loopback connections, including server behaviour no real server shows.
@Suite("Client against a scripted server", .timeLimit(.minutes(1)))
struct SMTPClientIntegrationTests {

    private typealias Step = FakeSMTPServer.Step

    /// Base64 of `\0user\0pass`, the AUTH PLAIN token for the test credentials.
    private let plainToken = "AHVzZXIAcGFzcw=="
    private let credentials = SMTPConfiguration.Credentials(username: "user", password: "pass")

    private let greeting = Step.send("220 fake.test ESMTP\r\n")

    /// Expects EHLO and replies advertising the given extensions.
    private func ehlo(_ extensions: String...) -> Step {
        let lines = ["fake.test"] + extensions
        let reply = lines.enumerated()
            .map { index, line in "250\(index == lines.count - 1 ? " " : "-")\(line)\r\n" }
            .joined()
        return .expect("EHLO ", reply: reply)
    }

    /// The steps of one accepted mail transaction.
    private func transaction(recipients: Int = 1) -> [Step] {
        [.expect("MAIL FROM:", reply: "250 ok\r\n")]
            + Array(repeating: .expect("RCPT TO:", reply: "250 ok\r\n"), count: recipients)
            + [.expect("DATA", reply: "354 go ahead\r\n"), .expectMessage(reply: "250 queued\r\n")]
    }

    private func configuration(
        for server: FakeSMTPServer,
        encryption: SMTPConfiguration.Encryption = .plaintext,
        credentials: SMTPConfiguration.Credentials? = nil,
        commandTimeout: Duration = .seconds(10),
        allowPlaintextAuthentication: Bool = false
    ) -> SMTPConfiguration {
        SMTPConfiguration(
            host: "127.0.0.1",
            port: server.port,
            encryption: encryption,
            credentials: credentials,
            connectionTimeout: .seconds(10),
            commandTimeout: commandTimeout,
            allowUntrustedCertificates: true,
            allowPlaintextAuthentication: allowPlaintextAuthentication
        )
    }

    private func makeEmail(subject: String = "Hello") throws -> Email {
        Email(
            from: try EmailAddress("alice@example.com", name: "Alice"),
            to: ["bob@example.com"],
            subject: subject,
            body: .plain("Hi Bob!\n.starts with a dot")
        )
    }

    private func withServer(
        _ script: [Step],
        implicitTLS: Bool = false,
        _ body: (FakeSMTPServer) async throws -> Void
    ) async throws {
        let server = try await FakeSMTPServer.start(script: script, implicitTLS: implicitTLS)
        do {
            try await body(server)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    /// The envelope commands the server received, reduced to their verbs.
    private func envelopeVerbs(_ lines: [String]) -> [String] {
        lines.compactMap { line in
            if line.hasPrefix("MAIL FROM:") { return "MAIL" }
            if line.hasPrefix("RCPT TO:") { return "RCPT" }
            if line == "DATA" { return "DATA" }
            return nil
        }
    }

    // MARK: Sending

    @Test func sendsEmailOverPlaintext() async throws {
        try await withServer([greeting, ehlo("8BITMIME")] + transaction(recipients: 2)) { server in
            var email = try makeEmail()
            email.bcc = ["secret@example.com"]
            try await SMTPClient.send(email, configuration: configuration(for: server))

            let lines = server.receivedLines
            #expect(lines.contains("EHLO localhost"))
            #expect(lines.contains("MAIL FROM:<alice@example.com>"))
            #expect(lines.contains("RCPT TO:<bob@example.com>"))
            #expect(lines.contains("From: Alice <alice@example.com>"))
            #expect(lines.contains("Subject: Hello"))
            #expect(lines.contains("Hi Bob!"))
            // A leading dot must arrive doubled, or it could end the message.
            #expect(lines.contains("..starts with a dot"))
            // Bcc recipients appear in the envelope only.
            #expect(lines.filter { $0.contains("secret@example.com") } == ["RCPT TO:<secret@example.com>"])
            #expect(lines.last == "QUIT")
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    @Test func sendsInternationalisedDomainInASCIIForm() async throws {
        try await withServer([greeting, ehlo()] + transaction()) { server in
            var email = try makeEmail()
            email.to = [try EmailAddress("tom.mueller@schönenberger.ch", name: "Tom Müller")]
            try await SMTPClient.send(email, configuration: configuration(for: server))

            let lines = server.receivedLines
            #expect(lines.contains("RCPT TO:<tom.mueller@xn--schnenberger-6ib.ch>"))
            #expect(lines.contains { $0.hasPrefix("To: ") && $0.hasSuffix("<tom.mueller@xn--schnenberger-6ib.ch>") })
            // Nothing but ASCII may go on the wire without SMTPUTF8.
            #expect(lines.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } })
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    @Test func sendsEmailOverImplicitTLS() async throws {
        try await withServer([greeting, ehlo()] + transaction(), implicitTLS: true) { server in
            try await SMTPClient.send(try makeEmail(), configuration: configuration(for: server, encryption: .tls))
            #expect(envelopeVerbs(server.receivedLines) == ["MAIL", "RCPT", "DATA"])
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    @Test func upgradesWithSTARTTLSThenAuthenticates() async throws {
        let script = [
            greeting,
            ehlo("STARTTLS"),
            .expectSTARTTLS(reply: "220 go ahead\r\n"),
            ehlo("AUTH PLAIN LOGIN"),
            .expect("AUTH PLAIN \(plainToken)", reply: "235 authenticated\r\n"),
        ] + transaction()
        try await withServer(script) { server in
            let configuration = configuration(for: server, encryption: .startTLS, credentials: credentials)
            try await SMTPClient.send(try makeEmail(), configuration: configuration)
            #expect(server.receivedLines.filter { $0.hasPrefix("EHLO ") }.count == 2)
            #expect(envelopeVerbs(server.receivedLines) == ["MAIL", "RCPT", "DATA"])
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    @Test func rejectedRecipientResetsTransactionAndKeepsConnection() async throws {
        let script = [
            greeting,
            ehlo(),
            .expect("MAIL FROM:", reply: "250 ok\r\n"),
            .expect("RCPT TO:", reply: "550 no such user\r\n"),
        ] + transaction()
        try await withServer(script) { server in
            let client = try await SMTPClient.connect(configuration: configuration(for: server))
            let email = try makeEmail()
            await #expect(
                throws: SMTPError.recipientRejected(address: "bob@example.com", code: 550, message: "no such user")
            ) {
                try await client.send(email)
            }
            #expect(server.receivedLines.contains("RSET"))
            #expect(client.isConnected)

            try await client.send(email)
            try await client.close()
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    @Test func concurrentSendsDoNotInterleave() async throws {
        try await withServer([greeting, ehlo()] + transaction() + transaction()) { server in
            let client = try await SMTPClient.connect(configuration: configuration(for: server))
            let first = try makeEmail(subject: "First")
            let second = try makeEmail(subject: "Second")
            async let firstResult: Void = client.send(first)
            async let secondResult: Void = client.send(second)
            _ = try await (firstResult, secondResult)
            try await client.close()

            #expect(envelopeVerbs(server.receivedLines) == ["MAIL", "RCPT", "DATA", "MAIL", "RCPT", "DATA"])
            #expect(server.receivedLines.contains("Subject: First"))
            #expect(server.receivedLines.contains("Subject: Second"))
            #expect(server.unexpectedLines.isEmpty)
        }
    }

    // MARK: Authentication

    @Test func refusesToAuthenticateWhenSTARTTLSIsNotOffered() async throws {
        // What a man-in-the-middle achieves by stripping STARTTLS from the EHLO reply.
        try await withServer([greeting, ehlo("AUTH PLAIN LOGIN")]) { server in
            let configuration = configuration(for: server, encryption: .startTLSIfAvailable, credentials: credentials)
            await #expect(throws: SMTPError.authenticationRequiresEncryption) {
                _ = try await SMTPClient.connect(configuration: configuration)
            }
            #expect(!server.receivedLines.contains { $0.hasPrefix("AUTH") })
        }
    }

    @Test func authenticatesOverPlaintextWhenOptedInAndRedactsLog() async throws {
        let script = [
            greeting,
            ehlo("AUTH PLAIN"),
            .expect("AUTH PLAIN \(plainToken)", reply: "235 authenticated\r\n"),
        ]
        try await withServer(script) { server in
            let log = FakeSMTPServer.Recorder()
            var configuration = configuration(
                for: server,
                credentials: credentials,
                allowPlaintextAuthentication: true
            )
            configuration.logHandler = { log.record($0.text) }
            let client = try await SMTPClient.connect(configuration: configuration)
            try await client.close()

            #expect(server.unexpectedLines.isEmpty)
            #expect(log.receivedLines.contains("AUTH PLAIN (credentials redacted)"))
            #expect(!log.receivedLines.contains { $0.contains(plainToken) })
        }
    }

    // MARK: Misbehaving servers

    @Test func rejectsRepliesInjectedAfterSTARTTLS() async throws {
        // The extra reply arrives in plaintext, ahead of the TLS handshake. It
        // must not be taken for the answer to the EHLO sent inside TLS.
        let script = [
            greeting,
            ehlo("STARTTLS"),
            .expect("STARTTLS", reply: "220 go ahead\r\n250-injected\r\n250 AUTH PLAIN\r\n"),
        ]
        try await withServer(script) { server in
            let configuration = configuration(for: server, encryption: .startTLS, credentials: credentials)
            await #expect(throws: SMTPError.protocolViolation("the server sent a reply that was not requested")) {
                _ = try await SMTPClient.connect(configuration: configuration)
            }
            #expect(!server.receivedLines.contains { $0.hasPrefix("AUTH") })
        }
    }

    @Test func rejectsPartialReplyInjectedAfterSTARTTLS() async throws {
        let script = [
            greeting,
            ehlo("STARTTLS"),
            .expect("STARTTLS", reply: "220 go ahead\r\n250-injected"),
        ]
        try await withServer(script) { server in
            let configuration = configuration(for: server, encryption: .startTLS)
            await #expect(throws: SMTPError.protocolViolation("the server sent data after accepting STARTTLS")) {
                _ = try await SMTPClient.connect(configuration: configuration)
            }
        }
    }

    @Test func unsolicitedReplyEndsConnection() async throws {
        let script = [
            greeting,
            ehlo(),
            .expect("MAIL FROM:", reply: "250 ok\r\n250 one reply too many\r\n"),
        ]
        try await withServer(script) { server in
            let client = try await SMTPClient.connect(configuration: configuration(for: server))
            let email = try makeEmail()
            await #expect(throws: SMTPError.protocolViolation("the server sent a reply that was not requested")) {
                try await client.send(email)
            }
            #expect(!client.isConnected)
            #expect(envelopeVerbs(server.receivedLines) == ["MAIL"])
        }
    }

    @Test func timeoutEndsConnection() async throws {
        let script = [greeting, ehlo(), .expect("MAIL FROM:", reply: nil)]
        try await withServer(script) { server in
            let configuration = configuration(for: server, commandTimeout: .milliseconds(300))
            let client = try await SMTPClient.connect(configuration: configuration)
            let email = try makeEmail()
            await #expect(throws: SMTPError.timeout) {
                try await client.send(email)
            }
            #expect(!client.isConnected)
            // The connection is not reused, so a late reply cannot be
            // attributed to a later command.
            await #expect(throws: SMTPError.timeout) {
                try await client.send(email)
            }
            #expect(envelopeVerbs(server.receivedLines) == ["MAIL"])
        }
    }

    @Test func overlyLongReplyLineEndsConnection() async throws {
        let flood = String(repeating: "x", count: SMTPResponseDecoder.maximumLineLength * 2)
        try await withServer([.send("220 " + flood)]) { server in
            await #expect(throws: SMTPError.protocolViolation("the server sent an overly long line")) {
                _ = try await SMTPClient.connect(configuration: configuration(for: server))
            }
        }
    }

    @Test func endlessMultiLineReplyEndsConnection() async throws {
        let lines = String(repeating: "220-more\r\n", count: SMTPResponseDecoder.maximumLineCount + 1)
        try await withServer([.send(lines)]) { server in
            await #expect(throws: SMTPError.protocolViolation("the server's reply has too many lines")) {
                _ = try await SMTPClient.connect(configuration: configuration(for: server))
            }
        }
    }

    // MARK: Configuration

    @Test func rejectsInvalidClientHostnameBeforeSendingAnything() async throws {
        try await withServer([greeting, ehlo()]) { server in
            var configuration = configuration(for: server)
            configuration.clientHostname = "localhost\r\nMAIL FROM:<mallory@example.com>"
            await #expect(throws: SMTPError.self) {
                _ = try await SMTPClient.connect(configuration: configuration)
            }
            #expect(server.receivedLines.isEmpty)
        }
    }
}
