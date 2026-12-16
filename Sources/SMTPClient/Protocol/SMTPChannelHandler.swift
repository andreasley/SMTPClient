import NIOCore

/// The last handler in the pipeline. Matches each server reply to the oldest
/// outstanding request and bridges the event-loop world to async/await.
///
/// SMTP is strictly request/reply, so the only reply the server may send
/// without being asked is the greeting. Anything else that arrives while no
/// request is outstanding is a protocol violation that ends the connection:
/// queueing it would attribute it to the next command, which lets a
/// man-in-the-middle inject replies (e.g. in plaintext ahead of STARTTLS).
///
/// All mutable state is only ever touched on the channel's event loop, which
/// is why the type is `@unchecked Sendable`.
final class SMTPChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SMTPResponse

    private struct PendingRequest {
        let id: Int
        let promise: EventLoopPromise<SMTPResponse>
        let timeoutTask: Scheduled<Void>
    }

    /// The decoder feeding this handler. Owned here so the handler can tell
    /// whether undecoded input is buffered (see ``verifyNoBufferedInput()``).
    let decoder = SMTPResponseDecoder()

    private let commandTimeout: TimeAmount
    private var pendingRequests: [PendingRequest] = []
    /// The server greeting, if it arrived before anyone asked for it.
    private var greeting: SMTPResponse?
    /// Whether the next unsolicited reply can still be the greeting.
    private var mayReceiveGreeting = true
    private var nextRequestID = 0
    private var terminalError: Error?

    init(commandTimeout: TimeAmount) {
        self.commandTimeout = commandTimeout
    }

    /// Creates the decoding handler that must precede this handler in the pipeline.
    func makeDecoderHandler() -> ByteToMessageHandler<SMTPResponseDecoder> {
        ByteToMessageHandler(decoder, maximumBufferSize: SMTPResponseDecoder.maximumLineLength)
    }

    // MARK: ChannelInboundHandler

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response = unwrapInboundIn(data)
        guard terminalError == nil else {
            return
        }
        if !pendingRequests.isEmpty {
            mayReceiveGreeting = false
            let request = pendingRequests.removeFirst()
            request.timeoutTask.cancel()
            request.promise.succeed(response)
        } else if mayReceiveGreeting {
            mayReceiveGreeting = false
            greeting = response
        } else {
            failAllPending(with: SMTPError.protocolViolation("the server sent a reply that was not requested"))
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if error is ByteToMessageDecoderError.PayloadTooLargeError {
            failAllPending(with: SMTPError.protocolViolation("the server sent an overly long line"))
        } else {
            failAllPending(with: error)
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        failAllPending(with: SMTPError.connectionClosed)
        context.fireChannelInactive()
    }

    private func failAllPending(with error: Error) {
        if terminalError == nil {
            terminalError = error
        }
        let requests = pendingRequests
        pendingRequests.removeAll()
        for request in requests {
            request.timeoutTask.cancel()
            request.promise.fail(error)
        }
    }

    // MARK: Sending

    /// Writes `payload` (if any) to the channel and waits for the next server
    /// reply. Passing `nil` just waits for a reply, which is used to receive
    /// the initial server greeting.
    func sendAndReceive(_ payload: ByteBuffer?, over channel: Channel) async throws -> SMTPResponse {
        try await send(payload, over: channel).get()
    }

    /// The future-based core of ``sendAndReceive(_:over:)``.
    func send(_ payload: ByteBuffer?, over channel: Channel) -> EventLoopFuture<SMTPResponse> {
        let eventLoop = channel.eventLoop
        return eventLoop.flatSubmit {
            if let terminalError = self.terminalError {
                return eventLoop.makeFailedFuture(terminalError)
            }
            let responseFuture = self.expectResponse(over: channel)
            if let payload {
                let writePromise = eventLoop.makePromise(of: Void.self)
                writePromise.futureResult.whenFailure { self.failAllPending(with: $0) }
                channel.writeAndFlush(payload, promise: writePromise)
            }
            return responseFuture
        }
    }

    /// Ensures nothing was received beyond the replies already handed out:
    /// no queued reply, no partial reply, no undecoded bytes.
    ///
    /// Must be called on the event loop right before the TLS handler is added
    /// for STARTTLS. Plaintext left over at that point would otherwise be
    /// interpreted as if it had arrived over the encrypted connection.
    func verifyNoBufferedInput() throws {
        if let terminalError {
            throw terminalError
        }
        guard greeting == nil, !decoder.hasBufferedInput else {
            throw SMTPError.protocolViolation("the server sent data after accepting STARTTLS")
        }
    }

    private func expectResponse(over channel: Channel) -> EventLoopFuture<SMTPResponse> {
        let eventLoop = channel.eventLoop
        eventLoop.assertInEventLoop()
        if let greeting {
            self.greeting = nil
            return eventLoop.makeSucceededFuture(greeting)
        }
        let id = nextRequestID
        nextRequestID += 1
        let promise = eventLoop.makePromise(of: SMTPResponse.self)
        let timeoutTask = eventLoop.scheduleTask(in: commandTimeout) {
            guard self.pendingRequests.contains(where: { $0.id == id }) else {
                return
            }
            // A reply that arrives after its command timed out could no
            // longer be matched to the right command, so a timeout ends the
            // connection instead of leaving it out of sync.
            self.failAllPending(with: SMTPError.timeout)
            channel.close(promise: nil)
        }
        pendingRequests.append(PendingRequest(id: id, promise: promise, timeoutTask: timeoutTask))
        return promise.futureResult
    }
}
