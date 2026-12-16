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
        ///
        /// An attacker on the network can suppress the server's STARTTLS
        /// offer, so this mode gives no protection against one. Credentials
        /// are still only sent if the connection ended up encrypted, unless
        /// ``SMTPConfiguration/allowPlaintextAuthentication`` is set.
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

        /// Picks the mechanism to authenticate with, given the mechanisms
        /// the server advertised (uppercased).
        func selectMechanism(advertised: Set<String>, isEncrypted: Bool) throws -> Mechanism {
            if let mechanism {
                return mechanism
            }
            // Without encryption, prefer the one mechanism that does not
            // put the password itself on the wire.
            if !isEncrypted && advertised.contains(Mechanism.cramMD5.rawValue) {
                return .cramMD5
            }
            // Some servers only advertise AUTH after STARTTLS or not at all;
            // default to PLAIN in that case.
            if advertised.isEmpty || advertised.contains(Mechanism.plain.rawValue) {
                return .plain
            }
            if advertised.contains(Mechanism.login.rawValue) {
                return .login
            }
            if advertised.contains(Mechanism.cramMD5.rawValue) {
                return .cramMD5
            }
            throw SMTPError.authenticationNotSupported(advertised: advertised.sorted())
        }
    }

    public var host: String
    public var port: Int
    public var encryption: Encryption
    public var credentials: Credentials?

    /// The hostname announced to the server in the EHLO command. Must be a
    /// hostname or an address literal such as `[192.0.2.1]`; connecting
    /// throws ``SMTPError/invalidConfiguration(_:)`` otherwise.
    public var clientHostname: String

    /// Maximum time to wait for the TCP connection to be established.
    public var connectionTimeout: Duration

    /// Maximum time to wait for the server's reply to a single command.
    public var commandTimeout: Duration

    /// Disables TLS certificate validation. Only use this for testing
    /// against servers with self-signed certificates.
    public var allowUntrustedCertificates: Bool

    /// Allows authenticating over an unencrypted connection, which exposes
    /// the credentials to anyone on the network path. By default, connecting
    /// fails with ``SMTPError/authenticationRequiresEncryption`` instead of
    /// sending credentials without TLS (``Encryption-swift.enum/plaintext``,
    /// or ``Encryption-swift.enum/startTLSIfAvailable`` when the server does
    /// not offer STARTTLS). Only use this for testing against local servers.
    public var allowPlaintextAuthentication: Bool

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
        allowUntrustedCertificates: Bool = false,
        allowPlaintextAuthentication: Bool = false
    ) {
        self.host = host
        self.port = port ?? Self.defaultPort(for: encryption)
        self.encryption = encryption
        self.credentials = credentials
        self.clientHostname = clientHostname
        self.connectionTimeout = connectionTimeout
        self.commandTimeout = commandTimeout
        self.allowUntrustedCertificates = allowUntrustedCertificates
        self.allowPlaintextAuthentication = allowPlaintextAuthentication
    }

    /// Checks the values that end up in SMTP commands.
    ///
    /// - Throws: ``SMTPError/invalidConfiguration(_:)`` if ``clientHostname``
    ///   is not a hostname or address literal. It is sent verbatim in the
    ///   EHLO command, so e.g. a line break in it would inject commands.
    func validate() throws {
        func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9":
                return true
            default:
                return false
            }
        }
        let scalars = clientHostname.unicodeScalars
        let isValid: Bool
        if scalars.first == "[" {
            // Address literal, e.g. [192.0.2.1] or [IPv6:2001:db8::1].
            isValid = scalars.count > 2 && scalars.last == "]"
                && scalars.dropFirst().dropLast().allSatisfy {
                    isAlphanumeric($0) || $0 == "." || $0 == ":" || $0 == "-"
                }
        } else {
            isValid = !scalars.isEmpty && scalars.count <= 255
                && scalars.allSatisfy { isAlphanumeric($0) || $0 == "." || $0 == "-" || $0 == "_" }
        }
        guard isValid else {
            throw SMTPError.invalidConfiguration(
                "the client hostname must be a hostname or an address literal such as [192.0.2.1]"
            )
        }
    }

    /// Throws unless credentials may be sent over a connection in the given state.
    func verifyAuthenticationAllowed(isEncrypted: Bool) throws {
        guard isEncrypted || allowPlaintextAuthentication else {
            throw SMTPError.authenticationRequiresEncryption
        }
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
        // The library default still permits TLS 1.0 and 1.1, which are
        // deprecated (RFC 8996).
        tls.minimumTLSVersion = .tlsv12
        if allowUntrustedCertificates {
            tls.certificateVerification = .none
        }
        return tls
    }
}
