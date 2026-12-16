import Foundation
import NIOCore
import NIOEmbedded
import NIOSSL
import Testing
@testable import SMTPClient

@Suite("Email address validation")
struct EmailAddressTests {

    @Test(arguments: [
        "alice@example.com",
        "alice.adams@sub.example.com",
        "user+tag@example.com",
        "o'brien@example.com",
        "a@b.c",
        "postmaster@[192.0.2.1]",
        "postmaster@[IPv6:2001:db8::1]",
    ])
    func acceptsValidAddresses(_ address: String) throws {
        #expect(try EmailAddress(address).address == address)
    }

    @Test(arguments: [
        "",
        "alice",
        "@example.com",
        "alice@",
        "alice bob@example.com",
        ".alice@example.com",
        "alice.@example.com",
        "ali..ce@example.com",
        "alice@example..com",
        "alice@-example.com",
        "alice@exam ple.com",
        // Canonically equivalent to "K" and "`", but not ASCII.
        "\u{212A}@example.com",
        "a\u{1FEF}b@example.com",
        "alice@example.com>\r\nRCPT TO:<spy@example.com",
        "alice@[192.0.2.1",
        String(repeating: "a", count: 65) + "@example.com",
        "alice@" + String(repeating: "a", count: 64) + ".com",
    ])
    func rejectsInvalidAddresses(_ address: String) {
        #expect(throws: SMTPError.self) {
            try EmailAddress(address)
        }
    }

    @Test func acceptsNonASCIIDisplayName() throws {
        #expect(try EmailAddress("alice@example.com", name: "Grüße GmbH").name == "Grüße GmbH")
    }

    @Test func rejectsControlCharactersInDisplayName() {
        #expect(throws: SMTPError.self) {
            try EmailAddress("alice@example.com", name: "Alice\r\nBcc: spy@example.com")
        }
    }
}

@Suite("MIME encoding")
struct MIMEEncodingTests {

    @Test func quotedPrintableKeepsPlainASCII() {
        #expect(MIMEEncoding.quotedPrintable("Hello, world!") == "Hello, world!")
    }

    @Test func quotedPrintableEncodesNonASCII() {
        #expect(MIMEEncoding.quotedPrintable("Grüße") == "Gr=C3=BC=C3=9Fe")
    }

    @Test func quotedPrintableEncodesEqualsSign() {
        #expect(MIMEEncoding.quotedPrintable("a=b") == "a=3Db")
    }

    @Test func quotedPrintableEncodesTrailingWhitespace() {
        #expect(MIMEEncoding.quotedPrintable("Hi \nthere") == "Hi=20\r\nthere")
    }

    @Test func quotedPrintableNormalizesLineEndings() {
        #expect(MIMEEncoding.quotedPrintable("a\r\nb\rc\nd") == "a\r\nb\r\nc\r\nd")
    }

    @Test func quotedPrintableWrapsLongLines() {
        let line = String(repeating: "a", count: 200)
        let encoded = MIMEEncoding.quotedPrintable(line)
        for encodedLine in encoded.components(separatedBy: "\r\n") {
            #expect(encodedLine.count <= 76)
        }
        // Removing the soft line breaks must restore the original text.
        #expect(encoded.replacingOccurrences(of: "=\r\n", with: "") == line)
    }

    @Test func headerTextLeavesASCIIUntouched() {
        #expect(MIMEEncoding.headerText("Plain subject") == "Plain subject")
    }

    @Test func headerTextEncodesNonASCII() {
        let encoded = MIMEEncoding.headerText("Grüße aus Zürich")
        #expect(encoded == "=?UTF-8?B?R3LDvMOfZSBhdXMgWsO8cmljaA==?=")
    }

    @Test func headerTextStripsLineBreaks() {
        #expect(MIMEEncoding.headerText("evil\r\nBcc: spy@example.com") == "evil  Bcc: spy@example.com")
    }

    @Test func encodedWordsSplitLongText() {
        let encoded = MIMEEncoding.encodedWords(String(repeating: "ü", count: 60))
        let words = encoded.components(separatedBy: "\r\n ")
        #expect(words.count > 1)
        for word in words {
            #expect(word.hasPrefix("=?UTF-8?B?"))
            #expect(word.hasSuffix("?="))
            #expect(word.count <= 75)
        }
    }

    @Test func addressFormatting() throws {
        #expect(MIMEEncoding.formatAddress(try EmailAddress("a@b.c", name: nil)) == "<a@b.c>")
        #expect(MIMEEncoding.formatAddress(try EmailAddress("a@b.c", name: "Alice")) == "Alice <a@b.c>")
        #expect(MIMEEncoding.formatAddress(try EmailAddress("a@b.c", name: "Smith, Alice")) == "\"Smith, Alice\" <a@b.c>")
    }

    @Test func rfc5322DateFormatting() {
        #expect(MIMEEncoding.rfc5322Date(Date(timeIntervalSince1970: 0)) == "Thu, 1 Jan 1970 00:00:00 +0000")
        #expect(MIMEEncoding.rfc5322Date(Date(timeIntervalSince1970: 1_752_845_000)) == "Fri, 18 Jul 2025 13:23:20 +0000")
    }

    @Test func dotStuffing() {
        #expect(MIMEEncoding.dotStuffed(".hi\r\n.line\r\nok\r\n") == "..hi\r\n..line\r\nok\r\n")
        #expect(MIMEEncoding.dotStuffed("no dots here\r\n") == "no dots here\r\n")
        #expect(MIMEEncoding.dotStuffed("a\r\n\r\n.b\r\n") == "a\r\n\r\n..b\r\n")
        #expect(MIMEEncoding.dotStuffed("") == "")
    }

    @Test func dotStuffingNeutralizesBareLineBreaks() {
        // Compared as bytes: "\r\n" is a single Character in a String.
        func stuffed(_ message: String) -> [UInt8] {
            Array(MIMEEncoding.dotStuffed(message).utf8)
        }
        #expect(stuffed("a\n.\nMAIL FROM:<x@y.z>\r\n") == Array("a\r\n..\r\nMAIL FROM:<x@y.z>\r\n".utf8))
        #expect(stuffed("a\r.\rb") == Array("a\r\n..\r\nb".utf8))
        #expect(stuffed("a\n\r\n.\r\n") == Array("a\r\n\r\n..\r\n".utf8))
    }
}

@Suite("Message rendering")
struct MessageRendererTests {

    private let sender = try! EmailAddress("alice@example.com", name: "Alice")

    private func render(_ email: Email) throws -> String {
        try MessageRenderer(
            email: email,
            date: Date(timeIntervalSince1970: 0),
            messageID: "<fixed@example.com>"
        ).render()
    }

    @Test func rendersBasicHeaders() throws {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            bcc: ["secret@example.com"],
            subject: "Hello",
            body: .plain("Hi Bob!")
        )
        let message = try render(email)
        #expect(message.contains("Date: Thu, 1 Jan 1970 00:00:00 +0000\r\n"))
        #expect(message.contains("Message-ID: <fixed@example.com>\r\n"))
        #expect(message.contains("From: Alice <alice@example.com>\r\n"))
        #expect(message.contains("To: <bob@example.com>\r\n"))
        #expect(message.contains("Subject: Hello\r\n"))
        #expect(message.contains("MIME-Version: 1.0\r\n"))
        #expect(message.contains("Hi Bob!"))
        #expect(message.hasSuffix("\r\n"))
        // Bcc recipients must never leak into the message.
        #expect(!message.contains("secret@example.com"))
    }

    @Test func rendersEncodedSubject() throws {
        let email = Email(from: sender, to: ["bob@example.com"], subject: "Grüße", body: .plain("hi"))
        #expect(try render(email).contains("Subject: =?UTF-8?B?R3LDvMOfZQ==?=\r\n"))
    }

    @Test func rendersAlternativeBody() throws {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Hello",
            body: .alternative(plain: "plain body", html: "<p>html body</p>")
        )
        let message = try render(email)
        #expect(message.contains("multipart/alternative"))
        #expect(message.contains("Content-Type: text/plain; charset=utf-8"))
        #expect(message.contains("Content-Type: text/html; charset=utf-8"))
        #expect(message.contains("plain body"))
        #expect(message.contains("<p>html body</p>"))
    }

    @Test func rendersAttachment() throws {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Report",
            body: .plain("See attached."),
            attachments: [
                Attachment(
                    filename: "hello.txt",
                    contentType: "text/plain",
                    data: Data("Hello attachment".utf8)
                )
            ]
        )
        let message = try render(email)
        #expect(message.contains("multipart/mixed"))
        #expect(message.contains("Content-Type: text/plain; name=\"hello.txt\""))
        #expect(message.contains("Content-Disposition: attachment; filename=\"hello.txt\""))
        #expect(message.contains("Content-Transfer-Encoding: base64"))
        #expect(message.contains(Data("Hello attachment".utf8).base64EncodedString()))
    }

    @Test func rendersInlineAttachmentAsRelated() throws {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Logo",
            body: .html("<img src=\"cid:logo\">"),
            attachments: [
                .inline(
                    filename: "logo.png",
                    contentType: "image/png",
                    data: Data([0x89, 0x50, 0x4E, 0x47]),
                    contentID: "logo"
                )
            ]
        )
        let message = try render(email)
        #expect(message.contains("multipart/related"))
        #expect(!message.contains("multipart/mixed"))
        #expect(message.contains("Content-ID: <logo>"))
        #expect(message.contains("Content-Disposition: inline; filename=\"logo.png\""))
    }

    @Test func rendersAdditionalHeaders() throws {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Urgent",
            body: .plain("hi"),
            additionalHeaders: ["X-Priority": "1"]
        )
        #expect(try render(email).contains("X-Priority: 1\r\n"))
    }

    @Test(arguments: [
        "text/plain\r\nX-Injected: 1",
        "text/plain\n.\nMAIL FROM:<mallory@example.com>",
        "text/plain\rX-Injected: 1",
        "text/pläin",
        "",
    ])
    func rejectsInvalidAttachmentContentType(contentType: String) {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Report",
            body: .plain("See attached."),
            attachments: [
                Attachment(filename: "hello.txt", contentType: contentType, data: Data("x".utf8))
            ]
        )
        #expect {
            try render(email)
        } throws: { error in
            guard case SMTPError.invalidAttachment(filename: "hello.txt", reason: _) = error else {
                return false
            }
            return true
        }
    }

    @Test(arguments: [
        "logo>\r\nX-Injected: 1",
        "logo\n.\n",
        "lo go",
        "<logo>",
        "",
    ])
    func rejectsInvalidAttachmentContentID(contentID: String) {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Logo",
            body: .html("<img src=\"cid:logo\">"),
            attachments: [
                .inline(filename: "logo.png", contentType: "image/png", data: Data([0x89]), contentID: contentID)
            ]
        )
        #expect {
            try render(email)
        } throws: { error in
            guard case SMTPError.invalidAttachment(filename: "logo.png", reason: _) = error else {
                return false
            }
            return true
        }
    }

    @Test(arguments: [
        "Bcc: mallory@example.com",
        "X-Test\r\nBcc",
        "X Test",
        "X-Tést",
        "",
    ])
    func rejectsInvalidAdditionalHeaderName(name: String) {
        let email = Email(
            from: sender,
            to: ["bob@example.com"],
            subject: "Hello",
            body: .plain("hi"),
            additionalHeaders: [name: "value"]
        )
        #expect {
            try render(email)
        } throws: { error in
            guard case SMTPError.invalidHeaderName(name, reason: _) = error else {
                return false
            }
            return true
        }
    }
}

@Suite("Response decoding")
struct SMTPResponseDecoderTests {

    @Test func decodesSingleLineResponse() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        try channel.writeInbound(ByteBuffer(string: "220 smtp.example.com ready\r\n"))
        let response = try channel.readInbound(as: SMTPResponse.self)
        #expect(response == SMTPResponse(code: 220, lines: ["smtp.example.com ready"]))
    }

    @Test func decodesMultiLineResponse() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        try channel.writeInbound(ByteBuffer(string: "250-smtp.example.com\r\n250-STARTTLS\r\n250 AUTH PLAIN LOGIN\r\n"))
        let response = try channel.readInbound(as: SMTPResponse.self)
        #expect(response == SMTPResponse(code: 250, lines: ["smtp.example.com", "STARTTLS", "AUTH PLAIN LOGIN"]))
    }

    @Test func decodesResponseSplitAcrossReads() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        try channel.writeInbound(ByteBuffer(string: "250-SIZE 35882577\r\n250 8BIT"))
        #expect(try channel.readInbound(as: SMTPResponse.self) == nil)
        try channel.writeInbound(ByteBuffer(string: "MIME\r\n"))
        let response = try channel.readInbound(as: SMTPResponse.self)
        #expect(response == SMTPResponse(code: 250, lines: ["SIZE 35882577", "8BITMIME"]))
    }

    @Test func decodesResponseWithoutText() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        try channel.writeInbound(ByteBuffer(string: "354\r\n"))
        let response = try channel.readInbound(as: SMTPResponse.self)
        #expect(response == SMTPResponse(code: 354, lines: [""]))
    }

    @Test func rejectsMalformedResponse() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        #expect(throws: (any Error).self) {
            try channel.writeInbound(ByteBuffer(string: "garbage\r\n"))
        }
    }

    @Test func replacesControlCharactersInReplyText() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        try channel.writeInbound(ByteBuffer(string: "250 ok\u{1B}[31m\u{07}\ttab\u{9B}\u{7F}\r\n"))
        let response = try channel.readInbound(as: SMTPResponse.self)
        #expect(response == SMTPResponse(code: 250, lines: ["ok\u{FFFD}[31m\u{FFFD}\ttab\u{FFFD}\u{FFFD}"]))
    }

    @Test func malformedResponseErrorCarriesNoControlCharacters() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        #expect(throws: SMTPError.malformedResponse("garbage\u{FFFD}[2J")) {
            try channel.writeInbound(ByteBuffer(string: "garbage\u{1B}[2J\r\n"))
        }
    }

    @Test func rejectsReplyWithTooManyLines() throws {
        let channel = EmbeddedChannel(handler: ByteToMessageHandler(SMTPResponseDecoder()))
        let lines = String(repeating: "250-x\r\n", count: SMTPResponseDecoder.maximumLineCount)
        try channel.writeInbound(ByteBuffer(string: lines))
        #expect(throws: SMTPError.self) {
            try channel.writeInbound(ByteBuffer(string: "250-x\r\n"))
        }
    }
}

@Suite("Serial gate", .timeLimit(.minutes(1)))
struct SerialGateTests {

    private actor Probe {
        private var active = 0
        private(set) var maximumActive = 0
        private(set) var entries = 0

        func enter() {
            active += 1
            entries += 1
            maximumActive = max(maximumActive, active)
        }

        func leave() {
            active -= 1
        }
    }

    @Test func grantsAccessToOneCallerAtATime() async {
        let gate = SerialGate()
        let probe = Probe()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    await gate.acquire()
                    await probe.enter()
                    await Task.yield()
                    await probe.leave()
                    gate.release()
                }
            }
        }
        #expect(await probe.entries == 50)
        #expect(await probe.maximumActive == 1)
    }

    @Test func canBeReacquiredAfterRelease() async {
        let gate = SerialGate()
        await gate.acquire()
        gate.release()
        await gate.acquire()
        gate.release()
    }
}

@Suite("Channel handler", .timeLimit(.minutes(1)))
struct SMTPChannelHandlerTests {

    private let handler = SMTPChannelHandler(commandTimeout: .seconds(60))
    private let channel = EmbeddedChannel()

    init() throws {
        try channel.pipeline.syncOperations.addHandler(handler.makeDecoderHandler())
        try channel.pipeline.syncOperations.addHandler(handler)
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 25)).wait()
    }

    private func receive(_ text: String) throws {
        try channel.writeInbound(ByteBuffer(string: text))
    }

    /// Sends a command (or just waits for a reply if `text` is `nil`). The
    /// embedded event loop only runs submitted work when told to.
    private func send(_ text: String?) -> EventLoopFuture<SMTPResponse> {
        let future = handler.send(text.map { ByteBuffer(string: $0) }, over: channel)
        channel.embeddedEventLoop.run()
        return future
    }

    private struct ReplyNotReceived: Error {}

    private final class ResultBox: @unchecked Sendable {
        var result: Result<SMTPResponse, any Error>?
    }

    /// Returns the outcome of `future` without ever blocking: an unfulfilled
    /// future is a test failure rather than a hang.
    private func result(of future: EventLoopFuture<SMTPResponse>) throws -> SMTPResponse {
        let box = ResultBox()
        future.whenComplete { box.result = $0 }
        channel.embeddedEventLoop.run()
        guard let result = box.result else {
            throw ReplyNotReceived()
        }
        return try result.get()
    }

    private func isProtocolViolation(_ error: any Error) -> Bool {
        if case SMTPError.protocolViolation = error {
            return true
        }
        return false
    }

    @Test func matchesRepliesToCommands() throws {
        // The greeting may arrive before anyone waits for it.
        try receive("220 ready\r\n")
        #expect(try result(of: send(nil)).code == 220)

        let reply = send("EHLO localhost\r\n")
        try receive("250 hello\r\n")
        #expect(try result(of: reply) == SMTPResponse(code: 250, lines: ["hello"]))
        #expect(channel.isActive)
    }

    @Test func unsolicitedReplyEndsConnection() throws {
        try receive("220 ready\r\n")
        try receive("250 injected\r\n")
        #expect(!channel.isActive)
        #expect(performing: {
            try result(of: send("EHLO localhost\r\n"))
        }, throws: isProtocolViolation)
    }

    @Test func replyInjectedAfterSTARTTLSIsNotCarriedOver() throws {
        try receive("220 ready\r\n")
        _ = try result(of: send(nil))

        let reply = send("STARTTLS\r\n")
        try receive("220 go ahead\r\n250-evil\r\n250 AUTH PLAIN\r\n")
        #expect(try result(of: reply).code == 220)
        #expect(performing: { try handler.verifyNoBufferedInput() }, throws: isProtocolViolation)
        #expect(!channel.isActive)
    }

    @Test(arguments: ["250-evil\r\n", "250 AUTH PL"])
    func partialReplyAfterSTARTTLSIsRejected(leftover: String) throws {
        let reply = send("STARTTLS\r\n")
        try receive("220 go ahead\r\n" + leftover)
        #expect(try result(of: reply).code == 220)
        #expect(performing: { try handler.verifyNoBufferedInput() }, throws: isProtocolViolation)
    }

    @Test func cleanSTARTTLSReplyIsAccepted() throws {
        let reply = send("STARTTLS\r\n")
        try receive("220 go ahead\r\n")
        #expect(try result(of: reply).code == 220)
        try handler.verifyNoBufferedInput()
    }

    @Test func timeoutEndsConnection() throws {
        let reply = send("NOOP\r\n")
        channel.embeddedEventLoop.advanceTime(by: .seconds(61))
        #expect(throws: SMTPError.timeout) {
            try result(of: reply)
        }
        #expect(!channel.isActive)
        // A late reply must not be handed to a later command.
        #expect(throws: SMTPError.timeout) {
            try result(of: send("NOOP\r\n"))
        }
    }

    @Test func overlyLongLineEndsConnection() throws {
        let reply = send("NOOP\r\n")
        let flood = String(repeating: "x", count: SMTPResponseDecoder.maximumLineLength + 1)
        // The decoder's error reaches the handler through the pipeline; whether
        // it is also rethrown by `writeInbound` is irrelevant here.
        try? receive("250 " + flood)
        #expect(performing: { try result(of: reply) }, throws: isProtocolViolation)
        #expect(!channel.isActive)
    }
}

@Suite("Capabilities")
struct SMTPCapabilitiesTests {

    @Test func parsesEHLOResponse() {
        let capabilities = SMTPCapabilities(ehloLines: [
            "smtp.example.com greets you",
            "STARTTLS",
            "AUTH PLAIN LOGIN CRAM-MD5",
            "SIZE 35882577",
        ])
        #expect(capabilities.supportsStartTLS)
        #expect(capabilities.supports("size"))
        #expect(!capabilities.supports("PIPELINING"))
        #expect(capabilities.authMechanisms == ["PLAIN", "LOGIN", "CRAM-MD5"])
        // The greeting line must not be treated as an extension.
        #expect(!capabilities.supports("smtp.example.com"))
    }

    @Test func emptyCapabilities() {
        let capabilities = SMTPCapabilities()
        #expect(!capabilities.supportsStartTLS)
        #expect(capabilities.authMechanisms.isEmpty)
    }
}

@Suite("Configuration")
struct SMTPConfigurationTests {

    @Test func defaultPorts() {
        #expect(SMTPConfiguration(host: "h", encryption: .plaintext).port == 25)
        #expect(SMTPConfiguration(host: "h", encryption: .tls).port == 465)
        #expect(SMTPConfiguration(host: "h", encryption: .startTLS).port == 587)
        #expect(SMTPConfiguration(host: "h", encryption: .startTLSIfAvailable).port == 587)
        #expect(SMTPConfiguration(host: "h", port: 2525).port == 2525)
    }

    @Test(arguments: ["localhost", "mail.example.com", "my_mac-2.local", "[192.0.2.1]", "[IPv6:2001:db8::1]"])
    func acceptsValidClientHostname(_ hostname: String) throws {
        try SMTPConfiguration(host: "h", clientHostname: hostname).validate()
    }

    @Test(arguments: [
        "",
        "localhost\r\nMAIL FROM:<mallory@example.com>",
        "local host",
        "localhost\n",
        "höst.example.com",
        "\u{212A}.example.com",
        "[192.0.2.1",
        "[]",
        String(repeating: "a", count: 256),
    ])
    func rejectsInvalidClientHostname(_ hostname: String) {
        #expect(throws: SMTPError.self) {
            try SMTPConfiguration(host: "h", clientHostname: hostname).validate()
        }
    }

    @Test func convertsTimeoutsWithoutOverflow() {
        #expect(TimeAmount(duration: .seconds(30)) == .seconds(30))
        #expect(TimeAmount(duration: .milliseconds(1500)) == .milliseconds(1500))
        #expect(TimeAmount(duration: .seconds(Int64.max)) == TimeAmount.maximumTimeout)
        #expect(TimeAmount(duration: .seconds(Int64.max / 1_000_000_000)) == TimeAmount.maximumTimeout)
        #expect(TimeAmount(duration: .seconds(-5)) == .nanoseconds(0))
        #expect(TimeAmount(duration: .seconds(Int64.min)) == .nanoseconds(0))
    }

    @Test func requiresModernTLSAndCertificateVerification() {
        let tls = SMTPConfiguration(host: "h").makeTLSConfiguration()
        #expect(tls.minimumTLSVersion == .tlsv12)
        #expect(tls.certificateVerification == .fullVerification)

        let untrusted = SMTPConfiguration(host: "h", allowUntrustedCertificates: true).makeTLSConfiguration()
        #expect(untrusted.minimumTLSVersion == .tlsv12)
        #expect(untrusted.certificateVerification == CertificateVerification.none)
    }

    @Test func refusesAuthenticationWithoutEncryptionByDefault() throws {
        let configuration = SMTPConfiguration(host: "h", encryption: .startTLSIfAvailable)
        try configuration.verifyAuthenticationAllowed(isEncrypted: true)
        #expect(throws: SMTPError.authenticationRequiresEncryption) {
            try configuration.verifyAuthenticationAllowed(isEncrypted: false)
        }
    }

    @Test func allowsPlaintextAuthenticationWhenOptedIn() throws {
        let configuration = SMTPConfiguration(host: "h", encryption: .plaintext, allowPlaintextAuthentication: true)
        try configuration.verifyAuthenticationAllowed(isEncrypted: false)
    }

    @Test func selectsAuthenticationMechanism() throws {
        let credentials = SMTPConfiguration.Credentials(username: "u", password: "p")
        let all: Set<String> = ["PLAIN", "LOGIN", "CRAM-MD5"]
        #expect(try credentials.selectMechanism(advertised: all, isEncrypted: true) == .plain)
        #expect(try credentials.selectMechanism(advertised: ["LOGIN", "CRAM-MD5"], isEncrypted: true) == .login)
        #expect(try credentials.selectMechanism(advertised: ["CRAM-MD5"], isEncrypted: true) == .cramMD5)
        #expect(try credentials.selectMechanism(advertised: [], isEncrypted: true) == .plain)
        // Without encryption, the password itself should stay off the wire if possible.
        #expect(try credentials.selectMechanism(advertised: all, isEncrypted: false) == .cramMD5)
        #expect(try credentials.selectMechanism(advertised: ["PLAIN", "LOGIN"], isEncrypted: false) == .plain)
        #expect(throws: SMTPError.authenticationNotSupported(advertised: ["XOAUTH2"])) {
            try credentials.selectMechanism(advertised: ["XOAUTH2"], isEncrypted: true)
        }

        let forced = SMTPConfiguration.Credentials(username: "u", password: "p", mechanism: .login)
        #expect(try forced.selectMechanism(advertised: all, isEncrypted: false) == .login)
    }
}
