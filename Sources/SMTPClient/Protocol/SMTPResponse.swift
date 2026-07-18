/// A complete (possibly multi-line) reply from the SMTP server.
struct SMTPResponse: Sendable, Equatable {

    /// The three-digit status code, e.g. 250.
    var code: Int

    /// The text of each line of the reply, without the status code prefix.
    var lines: [String]

    /// All reply lines joined into a single string.
    var message: String {
        lines.joined(separator: " ")
    }

    /// Whether the code indicates success or an intermediate positive state (2xx/3xx).
    var isPositive: Bool {
        code < 400
    }
}
