import NIOCore

/// The last handler in the pipeline. Matches each server reply to the oldest
/// outstanding request and bridges the event-loop world to async/await.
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

    private let commandTimeout: TimeAmount
    private var pendingRequests: [PendingRequest] = []
    /// Responses that arrived before anyone asked for them (the server
    /// greeting, in particular).
    private var unclaimedResponses: [SMTPResponse] = []
    private var nextRequestID = 0
    private var terminalError: Error?

    init(commandTimeout: TimeAmount) {
        self.commandTimeout = commandTimeout
    }

    // MARK: ChannelInboundHandler

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response = unwrapInboundIn(data)
        if pendingRequests.isEmpty {
            unclaimedResponses.append(response)
        } else {
            let request = pendingRequests.removeFirst()
            request.timeoutTask.cancel()
            request.promise.succeed(response)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        failAllPending(with: error)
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
        let eventLoop = channel.eventLoop
        let future: EventLoopFuture<SMTPResponse> = eventLoop.flatSubmit {
            if let terminalError = self.terminalError {
                return eventLoop.makeFailedFuture(terminalError)
            }
            let responseFuture = self.expectResponse(on: eventLoop)
            if let payload {
                let writePromise = eventLoop.makePromise(of: Void.self)
                writePromise.futureResult.whenFailure { self.failAllPending(with: $0) }
                channel.writeAndFlush(payload, promise: writePromise)
            }
            return responseFuture
        }
        return try await future.get()
    }

    private func expectResponse(on eventLoop: EventLoop) -> EventLoopFuture<SMTPResponse> {
        eventLoop.assertInEventLoop()
        if !unclaimedResponses.isEmpty {
            return eventLoop.makeSucceededFuture(unclaimedResponses.removeFirst())
        }
        let id = nextRequestID
        nextRequestID += 1
        let promise = eventLoop.makePromise(of: SMTPResponse.self)
        let timeoutTask = eventLoop.scheduleTask(in: commandTimeout) {
            guard let index = self.pendingRequests.firstIndex(where: { $0.id == id }) else {
                return
            }
            let request = self.pendingRequests.remove(at: index)
            request.promise.fail(SMTPError.timeout)
        }
        pendingRequests.append(PendingRequest(id: id, promise: promise, timeoutTask: timeoutTask))
        return promise.futureResult
    }
}
