import Foundation

/// A single line of the SMTP transaction, reported through
/// ``SMTPConfiguration/logHandler``.
public struct SMTPLogEntry: Sendable {

    /// Who produced the line.
    public enum Direction: String, Sendable {
        /// A command sent by the client.
        case client
        /// A reply received from the server.
        case server
    }

    public let direction: Direction

    /// The command or reply text, without the trailing CRLF. Credentials
    /// exchanged during authentication are redacted.
    public let text: String

    public let timestamp: Date

    public init(direction: Direction, text: String, timestamp: Date = Date()) {
        self.direction = direction
        self.text = text
        self.timestamp = timestamp
    }
}
