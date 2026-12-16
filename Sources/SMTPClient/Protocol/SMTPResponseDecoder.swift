import NIOCore

/// Decodes the raw byte stream from the server into ``SMTPResponse`` values,
/// accumulating multi-line replies (`250-...` continuation lines) until the
/// final line (`250 ...`) arrives.
final class SMTPResponseDecoder: ByteToMessageDecoder {
    typealias InboundOut = SMTPResponse

    /// The longest reply line accepted, in bytes. RFC 5321 allows 512; this
    /// is lenient but still bounds what a misbehaving server can make the
    /// client buffer. Enforced via `ByteToMessageHandler(maximumBufferSize:)`.
    static let maximumLineLength = 16 * 1024

    /// The most lines accepted in a single (multi-line) reply.
    static let maximumLineCount = 512

    private var accumulatedLines: [String] = []

    /// Whether input has been received that is not yet part of a decoded
    /// reply: undecoded bytes or the first lines of a multi-line reply.
    private(set) var hasBufferedInput = false

    func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        defer {
            hasBufferedInput = buffer.readableBytes > 0 || !accumulatedLines.isEmpty
        }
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

    /// Replaces control characters (other than tab) with U+FFFD. Reply text
    /// is chosen by the server and ends up in errors and log entries, where
    /// e.g. terminal escape sequences have no business.
    static func sanitized(_ line: String) -> String {
        func isControl(_ scalar: Unicode.Scalar) -> Bool {
            (scalar.value < 0x20 && scalar != "\t") || (0x7F...0x9F).contains(scalar.value)
        }
        guard line.unicodeScalars.contains(where: isControl) else {
            return line
        }
        var scalars = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            scalars.append(isControl(scalar) ? "\u{FFFD}" : scalar)
        }
        return String(scalars)
    }

    private func process(line rawLine: String) throws -> SMTPResponse? {
        let line = Self.sanitized(rawLine)
        guard line.count >= 3, let code = Int(line.prefix(3)), (100...599).contains(code) else {
            throw SMTPError.malformedResponse(line)
        }
        guard accumulatedLines.count < Self.maximumLineCount else {
            throw SMTPError.protocolViolation("the server's reply has too many lines")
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
