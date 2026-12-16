/// An email address with an optional display name.
///
/// Both parts are validated on creation, ensuring the address can be used
/// safely in the SMTP envelope (`MAIL FROM`/`RCPT TO`) and in message headers.
///
/// Conforms to `ExpressibleByStringLiteral`, so a plain address can be written
/// as a string. An invalid string literal is a programmer error and traps at
/// runtime; use ``init(_:name:)`` for untrusted input:
///
/// ```swift
/// let recipient: EmailAddress = "bob@example.com"
/// let sender = try EmailAddress("alice@example.com", name: "Alice Adams")
/// ```
public struct EmailAddress: Sendable, Hashable, ExpressibleByStringLiteral, CustomStringConvertible {

    /// The bare address, e.g. `alice@example.com`, in the ASCII form used in
    /// the SMTP envelope and in message headers.
    ///
    /// An internationalised domain is stored in its encoded form: creating
    /// an address with `tom@bücher.de` yields `tom@xn--bcher-kva.de`. Both
    /// spellings therefore compare equal.
    public let address: String

    /// An optional display name, e.g. `Alice Adams`. Non-ASCII names are
    /// automatically encoded when the message is rendered.
    public let name: String?

    /// Creates an address after validating it for use with SMTP.
    ///
    /// The address must have the form `local@domain`, where the local part is
    /// a dot-atom (RFC 5321; quoted local parts are not supported) and the
    /// domain is either a dot-separated sequence of labels or an address
    /// literal such as `[192.0.2.1]`. The display name may contain any
    /// characters except control characters.
    ///
    /// The domain may be internationalised (e.g. `bücher.de`); it is
    /// converted to its ASCII form (`xn--bcher-kva.de`), which every mail
    /// server understands. Its labels may contain letters, combining marks,
    /// digits and hyphens. The local part must be ASCII: non-ASCII local
    /// parts would need the SMTPUTF8 extension, which is not supported.
    ///
    /// - Throws: ``SMTPError/invalidAddress(_:reason:)`` if the address is
    ///   malformed, ``SMTPError/invalidDisplayName(_:reason:)`` if the name
    ///   contains characters that cannot appear in a header.
    public init(_ address: String, name: String? = nil) throws {
        let normalizedAddress = try Self.normalized(address: address)
        if let name {
            try Self.validate(displayName: name)
        }
        self.address = normalizedAddress
        self.name = name
    }

    public init(stringLiteral value: String) {
        do {
            try self.init(value)
        } catch {
            fatalError("Invalid email address literal: \(error)")
        }
    }

    public var description: String {
        if let name, !name.isEmpty {
            return "\(name) <\(address)>"
        }
        return address
    }

    // MARK: Validation

    /// Characters allowed in a dot-atom local part (`atext`, RFC 5321).
    private static let atext = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-/=?^_`{|}~")

    /// Validates an address and returns it in its ASCII (wire) form.
    private static func normalized(address: String) throws -> String {
        func fail(_ reason: String) -> SMTPError {
            SMTPError.invalidAddress(address, reason: reason)
        }
        guard let at = address.lastIndex(of: "@") else {
            throw fail("it does not contain '@'")
        }
        let local = address[..<at]
        // An internationalised domain is converted to ASCII first, so the
        // checks below always see what will go on the wire.
        let domain: String
        do {
            domain = try IDNA.asciiDomain(String(address[address.index(after: at)...]))
        } catch {
            throw fail(error.reason)
        }

        guard !local.isEmpty else {
            throw fail("the local part is empty")
        }
        guard local.count <= 64 else {
            throw fail("the local part exceeds 64 characters")
        }
        guard !local.hasPrefix("."), !local.hasSuffix("."), !local.contains("..") else {
            throw fail("the local part has a leading, trailing or doubled dot")
        }
        // The explicit ASCII check matters: Swift compares characters by
        // canonical equivalence, so e.g. the Kelvin sign (U+212A) equals "K"
        // and would otherwise pass as `atext`.
        guard local.allSatisfy({ $0.isASCII && ($0 == "." || atext.contains($0)) }) else {
            throw fail("the local part contains an unsupported character")
        }

        guard !domain.isEmpty else {
            throw fail("the domain is empty")
        }
        guard domain.count <= 255 else {
            throw fail("the domain exceeds 255 characters")
        }
        if domain.hasPrefix("[") {
            // Address literal, e.g. [192.0.2.1] or [IPv6:2001:db8::1].
            guard domain.hasSuffix("]"), domain.count > 2 else {
                throw fail("the address literal is malformed")
            }
            let literal = domain.dropFirst().dropLast()
            guard literal.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == ":" || $0 == "-") }) else {
                throw fail("the address literal contains an unsupported character")
            }
        } else {
            for label in domain.split(separator: ".", omittingEmptySubsequences: false) {
                guard !label.isEmpty else {
                    throw fail("the domain has an empty label")
                }
                guard label.count <= 63 else {
                    throw fail("a domain label exceeds 63 characters")
                }
                guard !label.hasPrefix("-"), !label.hasSuffix("-") else {
                    throw fail("a domain label starts or ends with a hyphen")
                }
                guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                    throw fail("the domain contains an unsupported character")
                }
            }
        }
        return "\(local)@\(domain)"
    }

    private static func validate(displayName name: String) throws {
        // Control characters (including CR/LF) would allow header injection;
        // everything else is quoted or encoded-word-encoded when rendering.
        guard name.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            throw SMTPError.invalidDisplayName(name, reason: "it contains a control character")
        }
    }
}
