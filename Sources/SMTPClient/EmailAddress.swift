/// An email address with an optional display name.
///
/// Conforms to `ExpressibleByStringLiteral`, so a plain address can be written
/// as a string:
///
/// ```swift
/// let recipient: EmailAddress = "bob@example.com"
/// let sender = EmailAddress("alice@example.com", name: "Alice Adams")
/// ```
public struct EmailAddress: Sendable, Hashable, ExpressibleByStringLiteral, CustomStringConvertible {

    /// The bare address, e.g. `alice@example.com`.
    public var address: String

    /// An optional display name, e.g. `Alice Adams`. Non-ASCII names are
    /// automatically encoded when the message is rendered.
    public var name: String?

    public init(_ address: String, name: String? = nil) {
        self.address = address
        self.name = name
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var description: String {
        if let name, !name.isEmpty {
            return "\(name) <\(address)>"
        }
        return address
    }
}
