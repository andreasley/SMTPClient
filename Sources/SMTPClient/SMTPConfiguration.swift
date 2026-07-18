import NIOSSL

/// Connection settings for an ``SMTPClient``.
public struct SMTPConfiguration: Sendable {

    /// How the connection to the server is encrypted.
    public enum Encryption: Sendable, Hashable {
        /// No encryption. Only use this for testing against local servers.
        case plaintext
        /// Implicit TLS: the whole connection is encrypted from the first
        /// byte. This is the common setup on port 465.
        case tls
        /// Connect in plaintext, then upgrade using the STARTTLS command.
        /// Fails if the server does not support STARTTLS. This is the common
        /// setup on port 587.
        case startTLS
        /// Like ``startTLS``, but silently continues without encryption if
        /// the server does not support STARTTLS.
        case startTLSIfAvailable
    }

    /// Credentials for SMTP authentication.
    public struct Credentials: Sendable {

        /// An SMTP authentication mechanism.
        public enum Mechanism: String, Sendable, CaseIterable {
            case plain = "PLAIN"
            case login = "LOGIN"
            case cramMD5 = "CRAM-MD5"
        }

        public var username: String
        public var password: String

        /// Forces a specific mechanism. When `nil` (the default), the client
        /// picks one based on what the server advertises.
        public var mechanism: Mechanism?

        public init(username: String, password: String, mechanism: Mechanism? = nil) {
            self.username = username
            self.password = password
            self.mechanism = mechanism
        }
    }

    public var host: String
    public var port: Int
    public var encryption: Encryption
    public var credentials: Credentials?

    /// The hostname announced to the server in the EHLO command.
    public var clientHostname: String

    /// Maximum time to wait for the TCP connection to be established.
    public var connectionTimeout: Duration

    /// Maximum time to wait for the server's reply to a single command.
    public var commandTimeout: Duration

    /// Disables TLS certificate validation. Only use this for testing
    /// against servers with self-signed certificates.
    public var allowUntrustedCertificates: Bool

    /// Called with every command sent and reply received, e.g. to display
    /// a transaction log. Credentials exchanged during authentication are
    /// redacted, and message content is summarized rather than logged in
    /// full. May be invoked on arbitrary threads.
    public var logHandler: (@Sendable (SMTPLogEntry) -> Void)?

    /// Creates a configuration.
    ///
    /// - Parameters:
    ///   - host: The server's hostname, e.g. `smtp.example.com`.
    ///   - port: The server's port. When `nil`, a default is derived from
    ///     `encryption`: 465 for ``Encryption-swift.enum/tls``, 25 for
    ///     ``Encryption-swift.enum/plaintext``, and 587 otherwise.
    ///   - encryption: How to encrypt the connection. Defaults to ``Encryption-swift.enum/startTLS``.
    ///   - credentials: Credentials for authentication, or `nil` to skip AUTH.
    public init(
        host: String,
        port: Int? = nil,
        encryption: Encryption = .startTLS,
        credentials: Credentials? = nil,
        clientHostname: String = "localhost",
        connectionTimeout: Duration = .seconds(30),
        commandTimeout: Duration = .seconds(60),
        allowUntrustedCertificates: Bool = false
    ) {
        self.host = host
        self.port = port ?? Self.defaultPort(for: encryption)
        self.encryption = encryption
        self.credentials = credentials
        self.clientHostname = clientHostname
        self.connectionTimeout = connectionTimeout
        self.commandTimeout = commandTimeout
        self.allowUntrustedCertificates = allowUntrustedCertificates
    }

    static func defaultPort(for encryption: Encryption) -> Int {
        switch encryption {
        case .tls:
            return 465
        case .plaintext:
            return 25
        case .startTLS, .startTLSIfAvailable:
            return 587
        }
    }

    func makeTLSConfiguration() -> TLSConfiguration {
        var tls = TLSConfiguration.makeClientConfiguration()
        if allowUntrustedCertificates {
            tls.certificateVerification = .none
        }
        return tls
    }
}
