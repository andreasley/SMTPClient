import NIOCore

/// Decodes the raw byte stream from the server into ``SMTPResponse`` values,
/// accumulating multi-line replies (`250-...` continuation lines) until the
/// final line (`250 ...`) arrives.
final class SMTPResponseDecoder: ByteToMessageDecoder {
    typealias InboundOut = SMTPResponse

    private var accumulatedLines: [String] = []

    func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        guard let line = buffer.readCRLFTerminatedLine() else {
            return .needMoreData
        }
        if let response = try process(line: line) {
            context.fireChannelRead(wrapInboundOut(response))
        }
        return .continue
    }

    func decodeLast(context: ChannelHandlerContext, buffer: inout ByteBuffer, seenEOF: Bool) throws -> DecodingState {
        try decode(context: context, buffer: &buffer)
    }

    private func process(line: String) throws -> SMTPResponse? {
        guard line.count >= 3, let code = Int(line.prefix(3)), (100...599).contains(code) else {
            throw SMTPError.malformedResponse(line)
        }
        let rest = line.dropFirst(3)
        let isFinalLine = rest.first != "-"
        accumulatedLines.append(String(rest.dropFirst(rest.isEmpty ? 0 : 1)))
        guard isFinalLine else {
            return nil
        }
        let response = SMTPResponse(code: code, lines: accumulatedLines)
        accumulatedLines = []
        return response
    }
}

extension ByteBuffer {
    /// Reads a single line terminated by `\r\n` (leniently also accepting a
    /// bare `\n`), or returns `nil` if no complete line is buffered yet.
    mutating func readCRLFTerminatedLine() -> String? {
        let view = readableBytesView
        guard let newlineIndex = view.firstIndex(of: UInt8(ascii: "\n")) else {
            return nil
        }
        // Read up to (not including) the "\n", then consume the "\n" itself.
        // The terminator must not end up in the string: "\r\n" is a single
        // Character there, which would break suffix checks.
        guard var line = readString(length: newlineIndex - view.startIndex) else {
            return nil
        }
        moveReaderIndex(forwardBy: 1)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }
}
