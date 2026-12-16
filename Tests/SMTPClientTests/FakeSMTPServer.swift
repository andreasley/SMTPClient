import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// A scripted SMTP server for tests, listening on a random loopback port.
///
/// Each connection walks through the same list of ``Step``s. Replies are
/// written verbatim, so a script can make the server behave in ways no real
/// server would: inject extra replies, stay silent, send oversized lines.
///
/// `QUIT` and `RSET` are answered automatically when the script does not
/// expect them, since the client sends them on its own while cleaning up.
/// Any other line the script does not expect is answered with `500` and
/// collected in ``unexpectedLines``.
final class FakeSMTPServer: Sendable {

    enum Step: Sendable {
        /// Sends text without waiting for the client (e.g. the greeting).
        case send(String)
        /// Waits for a line starting with the given prefix, then sends the
        /// reply. A `nil` reply leaves the client waiting.
        case expect(String, reply: String?)
        /// Waits for `STARTTLS`, sends the reply in plaintext, then starts
        /// the TLS handshake.
        case expectSTARTTLS(reply: String)
        /// Consumes message content up to the terminating `.` line, then
        /// sends the reply.
        case expectMessage(reply: String)
        /// Closes the connection.
        case close
    }

    /// Everything the client sent, line by line, shared across connections.
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var received: [String] = []
        private var unexpected: [String] = []

        func record(_ line: String, unexpected isUnexpected: Bool = false) {
            lock.lock()
            defer { lock.unlock() }
            if isUnexpected {
                unexpected.append(line)
            } else {
                received.append(line)
            }
        }

        var receivedLines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return received
        }

        var unexpectedLines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return unexpected
        }
    }

    struct StartError: Error {}

    let port: Int
    private let channel: Channel
    private let recorder: Recorder

    /// All lines received from clients, without line endings.
    var receivedLines: [String] {
        recorder.receivedLines
    }

    /// Lines the script did not expect at the point they arrived.
    var unexpectedLines: [String] {
        recorder.unexpectedLines
    }

    private init(port: Int, channel: Channel, recorder: Recorder) {
        self.port = port
        self.channel = channel
        self.recorder = recorder
    }

    /// Starts a server. With `implicitTLS`, connections are encrypted from
    /// the first byte (as on port 465).
    static func start(script: [Step], implicitTLS: Bool = false) async throws -> FakeSMTPServer {
        let recorder = Recorder()
        let sslContext = try NIOSSLContext(configuration: TestCertificate.serverConfiguration())
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    if implicitTLS {
                        try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: sslContext))
                    }
                    try channel.pipeline.syncOperations.addHandler(
                        ScriptHandler(script: script, recorder: recorder, sslContext: sslContext)
                    )
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        guard let port = channel.localAddress?.port else {
            try? await channel.close().get()
            throw StartError()
        }
        return FakeSMTPServer(port: port, channel: channel, recorder: recorder)
    }

    /// Stops accepting connections.
    func stop() async {
        try? await channel.close().get()
    }
}

/// Plays a script for one connection. Only used on the channel's event loop.
private final class ScriptHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var steps: ArraySlice<FakeSMTPServer.Step>
    private let recorder: FakeSMTPServer.Recorder
    private let sslContext: NIOSSLContext
    private var pendingInput = ByteBuffer()
    /// Set while the reply to STARTTLS is on its way out; input is not
    /// interpreted until the TLS handler is in place.
    private var isStartingTLS = false

    init(script: [FakeSMTPServer.Step], recorder: FakeSMTPServer.Recorder, sslContext: NIOSSLContext) {
        self.steps = script[...]
        self.recorder = recorder
        self.sslContext = sslContext
    }

    func channelActive(context: ChannelHandlerContext) {
        advance(context: context)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var chunk = unwrapInboundIn(data)
        pendingInput.writeBuffer(&chunk)
        processPendingInput(context: context)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        // E.g. the client dropping the connection mid-handshake.
        context.close(promise: nil)
    }

    private func processPendingInput(context: ChannelHandlerContext) {
        while !isStartingTLS, let line = readLine() {
            handle(line: line, context: context)
        }
    }

    /// Reads one line (terminated by LF, with an optional CR) from the input.
    private func readLine() -> String? {
        let view = pendingInput.readableBytesView
        guard let newlineIndex = view.firstIndex(of: UInt8(ascii: "\n")) else {
            return nil
        }
        var bytes = Array(view[view.startIndex..<newlineIndex])
        pendingInput.moveReaderIndex(forwardBy: bytes.count + 1)
        if bytes.last == UInt8(ascii: "\r") {
            bytes.removeLast()
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func handle(line: String, context: ChannelHandlerContext) {
        recorder.record(line)
        switch steps.first {
        case .expectMessage(let reply):
            if line == "." {
                steps.removeFirst()
                write(reply, context: context)
                advance(context: context)
            }
        case .expect(let prefix, let reply) where line.hasPrefix(prefix):
            steps.removeFirst()
            if let reply {
                write(reply, context: context)
            }
            advance(context: context)
        case .expectSTARTTLS(let reply) where line == "STARTTLS":
            steps.removeFirst()
            startTLS(reply: reply, context: context)
        default:
            if line == "QUIT" {
                write("221 bye\r\n", context: context)
                context.close(promise: nil)
            } else if line == "RSET" {
                write("250 reset\r\n", context: context)
            } else {
                recorder.record(line, unexpected: true)
                write("500 unexpected command\r\n", context: context)
            }
        }
    }

    /// Performs the steps that do not wait for the client.
    private func advance(context: ChannelHandlerContext) {
        while let step = steps.first {
            switch step {
            case .send(let text):
                steps.removeFirst()
                write(text, context: context)
            case .close:
                steps.removeFirst()
                context.close(promise: nil)
                return
            case .expect, .expectSTARTTLS, .expectMessage:
                return
            }
        }
    }

    private func startTLS(reply: String, context: ChannelHandlerContext) {
        isStartingTLS = true
        // The reply must leave in plaintext, so the TLS handler may only be
        // added once it has been written.
        let bound = NIOLoopBound((handler: self, context: context), eventLoop: context.eventLoop)
        let sslContext = self.sslContext
        let promise = context.eventLoop.makePromise(of: Void.self)
        promise.futureResult.whenComplete { result in
            let (handler, context) = bound.value
            do {
                try result.get()
                try context.pipeline.syncOperations.addHandler(
                    NIOSSLServerHandler(context: sslContext),
                    position: .first
                )
            } catch {
                context.close(promise: nil)
                return
            }
            handler.isStartingTLS = false
            handler.advance(context: context)
            handler.processPendingInput(context: context)
        }
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: reply)), promise: promise)
    }

    private func write(_ text: String, context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: text)), promise: nil)
    }
}

/// A self-signed certificate for `localhost`, valid until 2126.
///
/// The private key is deliberately public: it was generated for these tests
/// only and protects nothing. Clients in tests connect with
/// `allowUntrustedCertificates`.
enum TestCertificate {

    static let certificatePEM = """
        -----BEGIN CERTIFICATE-----
        MIIBGTCBwAIJAK+BAZ59ZtDmMAoGCCqGSM49BAMCMBQxEjAQBgNVBAMMCWxvY2Fs
        aG9zdDAgFw0yNjEyMTYyMDQzMjNaGA8yMTI2MTEyMjIwNDMyM1owFDESMBAGA1UE
        AwwJbG9jYWxob3N0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEVLG/3awCQ/gb
        uO4nYEMGOHYR6YKUI+lsKwCIcd+mJ1fwkGXk0y23+O18Dnr0KApZmiYt39ZPy6bR
        pujC18j5uDAKBggqhkjOPQQDAgNIADBFAiEAuisJfF2mKABR0BnxZ4TUtyy9nlZT
        /nsvOhd2+ldTaaMCIFabBEpdbe2zFg/f+nOjKJGCpgDkb99dMSE67AYD5QEb
        -----END CERTIFICATE-----
        """

    static let privateKeyPEM = """
        -----BEGIN EC PRIVATE KEY-----
        MHcCAQEEIBJ0cRXWrGUZ1+1hPkfbyk6afO64DNs0F48ey/6UEQJaoAoGCCqGSM49
        AwEHoUQDQgAEVLG/3awCQ/gbuO4nYEMGOHYR6YKUI+lsKwCIcd+mJ1fwkGXk0y23
        +O18Dnr0KApZmiYt39ZPy6bRpujC18j5uA==
        -----END EC PRIVATE KEY-----
        """

    static func serverConfiguration() throws -> TLSConfiguration {
        let certificate = try NIOSSLCertificate(bytes: Array(certificatePEM.utf8), format: .pem)
        let privateKey = try NIOSSLPrivateKey(bytes: Array(privateKeyPEM.utf8), format: .pem)
        return TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(certificate)],
            privateKey: .privateKey(privateKey)
        )
    }
}
