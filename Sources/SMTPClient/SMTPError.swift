/// Errors thrown by ``SMTPClient`` and ``EmailAddress``.
public enum SMTPError: Error, Sendable, Equatable, CustomStringConvertible {

    /// The address passed to ``EmailAddress/init(_:name:)`` cannot be used
    /// with SMTP; the reason describes the offending part.
    case invalidAddress(String, reason: String)

    /// The display name passed to ``EmailAddress/init(_:name:)`` cannot be
    /// used in a message header.
    case invalidDisplayName(String, reason: String)

    /// An attachment's content type or content ID contains characters that
    /// cannot appear in a message header (e.g. line breaks).
    case invalidAttachment(filename: String, reason: String)

    /// A name in ``Email/additionalHeaders`` is not a valid header field name.
    case invalidHeaderName(String, reason: String)

    /// A value in the ``SMTPConfiguration`` cannot be used; the reason
    /// describes the offending setting.
    case invalidConfiguration(String)

    /// The connection to the server was closed unexpectedly.
    case connectionClosed

    /// The server did not respond within the configured command timeout.
    /// The connection is closed when this happens, because a late reply
    /// could no longer be matched to its command.
    case timeout

    /// The server sent a line that could not be parsed as an SMTP response.
    case malformedResponse(String)

    /// The server broke the rules of the SMTP conversation, e.g. by sending a
    /// reply nobody asked for, an oversized reply, or data ahead of the TLS
    /// handshake. The connection is closed when this happens.
    case protocolViolation(String)

    /// The server replied with a status code the client did not expect at this
    /// point in the conversation (e.g. a 5xx error to a command).
    case unexpectedResponse(code: Int, message: String)

    /// Encryption was configured as ``SMTPConfiguration/Encryption-swift.enum/startTLS``
    /// but the server does not advertise the STARTTLS extension.
    case startTLSNotSupported

    /// Credentials were configured but the connection is not encrypted, and
    /// ``SMTPConfiguration/allowPlaintextAuthentication`` is not set.
    case authenticationRequiresEncryption

    /// None of the authentication mechanisms advertised by the server are
    /// supported by this client.
    case authenticationNotSupported(advertised: [String])

    /// The server rejected the provided credentials.
    case authenticationFailed(code: Int, message: String)

    /// The server rejected one of the recipients.
    case recipientRejected(address: String, code: Int, message: String)

    /// The email has no recipients (`to`, `cc` and `bcc` are all empty).
    case missingRecipients

    public var description: String {
        switch self {
        case .invalidAddress(let address, let reason):
            return "The email address '\(address)' is invalid: \(reason)."
        case .invalidDisplayName(let name, let reason):
            return "The display name '\(name)' is invalid: \(reason)."
        case .invalidAttachment(let filename, let reason):
            return "The attachment '\(filename)' is invalid: \(reason)."
        case .invalidHeaderName(let name, let reason):
            return "The header name '\(name)' is invalid: \(reason)."
        case .invalidConfiguration(let reason):
            return "The SMTP configuration is invalid: \(reason)."
        case .connectionClosed:
            return "The connection to the SMTP server was closed unexpectedly."
        case .timeout:
            return "The SMTP server did not respond in time."
        case .malformedResponse(let line):
            return "The SMTP server sent a malformed response: \(line)"
        case .protocolViolation(let reason):
            return "The SMTP server violated the protocol: \(reason)."
        case .unexpectedResponse(let code, let message):
            return "The SMTP server replied with an unexpected response (\(code)): \(message)"
        case .startTLSNotSupported:
            return "The SMTP server does not support STARTTLS."
        case .authenticationRequiresEncryption:
            return "The connection is not encrypted, so the credentials were not sent."
        case .authenticationNotSupported(let advertised):
            return "None of the server's authentication mechanisms are supported: \(advertised.joined(separator: ", "))"
        case .authenticationFailed(let code, let message):
            return "Authentication failed (\(code)): \(message)"
        case .recipientRejected(let address, let code, let message):
            return "The recipient \(address) was rejected (\(code)): \(message)"
        case .missingRecipients:
            return "The email has no recipients."
        }
    }
}
