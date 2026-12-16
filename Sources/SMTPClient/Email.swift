/// An email message.
///
/// ```swift
/// let email = Email(
///     from: try EmailAddress("alice@example.com", name: "Alice"),
///     to: ["bob@example.com"],
///     subject: "Monthly report",
///     body: .alternative(plain: "See attached.", html: "<p>See attached.</p>"),
///     attachments: [
///         Attachment(filename: "report.pdf", contentType: "application/pdf", data: pdfData)
///     ]
/// )
/// ```
public struct Email: Sendable {

    /// The body of an email.
    public enum Body: Sendable {
        /// A plain-text body.
        case plain(String)
        /// An HTML body.
        case html(String)
        /// Both a plain-text and an HTML representation; the receiving client
        /// picks whichever it can display (`multipart/alternative`).
        case alternative(plain: String, html: String)
    }

    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]

    /// Blind-carbon-copy recipients. They receive the message but are never
    /// listed in the message headers.
    public var bcc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var subject: String
    public var body: Body
    public var attachments: [Attachment]

    /// Extra headers to add to the message, e.g. `["X-Priority": "1"]`.
    /// Values must be ASCII; use them for machine-readable headers only.
    /// Names must be valid header field names (printable ASCII without
    /// spaces or colons), otherwise sending throws
    /// ``SMTPError/invalidHeaderName(_:reason:)``.
    public var additionalHeaders: [String: String]

    public init(
        from: EmailAddress,
        to: [EmailAddress] = [],
        cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [],
        replyTo: [EmailAddress] = [],
        subject: String,
        body: Body,
        attachments: [Attachment] = [],
        additionalHeaders: [String: String] = [:]
    ) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.replyTo = replyTo
        self.subject = subject
        self.body = body
        self.attachments = attachments
        self.additionalHeaders = additionalHeaders
    }

    /// All envelope recipients (`to` + `cc` + `bcc`).
    public var allRecipients: [EmailAddress] {
        to + cc + bcc
    }
}
