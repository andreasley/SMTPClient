import Foundation

/// Renders an ``Email`` into a complete RFC 5322 / MIME message ready to be
/// transmitted with the DATA command.
///
/// Depending on the email's content, the resulting structure is nested as:
///
/// ```
/// multipart/mixed            (if there are regular attachments)
/// └─ multipart/related       (if there are inline attachments)
///    └─ multipart/alternative (if there is both a plain and an HTML body)
///       ├─ text/plain
///       └─ text/html
/// ```
struct MessageRenderer {

    private struct Part {
        var headers: [(String, String)]
        var body: String
    }

    let email: Email
    var date: Date = Date()
    var messageID: String?

    /// Renders the message.
    ///
    /// - Throws: ``SMTPError/invalidAttachment(filename:reason:)`` or
    ///   ``SMTPError/invalidHeaderName(_:reason:)`` if a value that is placed
    ///   verbatim into a header could break out of it (header injection).
    func render() throws -> String {
        try validate()
        var headers: [(String, String)] = []
        headers.append(("Date", MIMEEncoding.rfc5322Date(date)))
        headers.append(("Message-ID", messageID ?? Self.generateMessageID(for: email.from)))
        headers.append(("From", MIMEEncoding.formatAddress(email.from)))
        if !email.to.isEmpty {
            headers.append(("To", MIMEEncoding.formatAddressList(email.to)))
        }
        if !email.cc.isEmpty {
            headers.append(("Cc", MIMEEncoding.formatAddressList(email.cc)))
        }
        // Note: bcc recipients deliberately never appear in the headers.
        if !email.replyTo.isEmpty {
            headers.append(("Reply-To", MIMEEncoding.formatAddressList(email.replyTo)))
        }
        if !email.subject.isEmpty {
            headers.append(("Subject", MIMEEncoding.headerText(email.subject)))
        }
        for (name, value) in email.additionalHeaders.sorted(by: { $0.key < $1.key }) {
            headers.append((name, MIMEEncoding.headerText(value)))
        }
        headers.append(("MIME-Version", "1.0"))

        let root = rootPart()
        headers.append(contentsOf: root.headers)

        var message = headers.map { "\($0): \($1)" }.joined(separator: "\r\n")
        message += "\r\n\r\n"
        message += root.body
        if !message.hasSuffix("\r\n") {
            message += "\r\n"
        }
        return message
    }

    static func generateMessageID(for from: EmailAddress) -> String {
        let domain = from.address.split(separator: "@").last.map(String.init) ?? "localhost"
        return "<\(UUID().uuidString)@\(domain)>"
    }

    // MARK: Validation

    /// Rejects values that are interpolated verbatim into headers and could
    /// otherwise inject headers, body content or (via bare line feeds) SMTP
    /// commands. Done here rather than in the initializers because the
    /// affected properties are mutable.
    private func validate() throws {
        for name in email.additionalHeaders.keys {
            guard !name.isEmpty else {
                throw SMTPError.invalidHeaderName(name, reason: "it is empty")
            }
            // RFC 5322 field name: printable ASCII except space and colon.
            guard name.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && $0 != ":" }) else {
                throw SMTPError.invalidHeaderName(
                    name,
                    reason: "it may only contain printable ASCII characters other than space and ':'"
                )
            }
        }
        for attachment in email.attachments {
            func fail(_ reason: String) -> SMTPError {
                SMTPError.invalidAttachment(filename: attachment.filename, reason: reason)
            }
            let contentType = attachment.contentType
            guard !contentType.isEmpty else {
                throw fail("the content type is empty")
            }
            guard contentType.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else {
                throw fail("the content type may only contain printable ASCII characters")
            }
            if let contentID = attachment.contentID {
                guard !contentID.isEmpty else {
                    throw fail("the content ID is empty")
                }
                guard contentID.unicodeScalars.allSatisfy({
                    $0.value > 0x20 && $0.value < 0x7F && $0 != "<" && $0 != ">"
                }) else {
                    throw fail("the content ID may only contain printable ASCII characters other than space, '<' and '>'")
                }
            }
        }
    }

    // MARK: Part construction

    private func rootPart() -> Part {
        let bodyPart: Part
        switch email.body {
        case .plain(let text):
            bodyPart = textPart(text, subtype: "plain")
        case .html(let html):
            bodyPart = textPart(html, subtype: "html")
        case .alternative(let plain, let html):
            bodyPart = multipart("alternative", parts: [
                textPart(plain, subtype: "plain"),
                textPart(html, subtype: "html"),
            ])
        }

        let inline = email.attachments.filter(\.isInline)
        let regular = email.attachments.filter { !$0.isInline }

        var root = bodyPart
        if !inline.isEmpty {
            root = multipart("related", parts: [root] + inline.map(attachmentPart))
        }
        if !regular.isEmpty {
            root = multipart("mixed", parts: [root] + regular.map(attachmentPart))
        }
        return root
    }

    private func textPart(_ content: String, subtype: String) -> Part {
        Part(
            headers: [
                ("Content-Type", "text/\(subtype); charset=utf-8"),
                ("Content-Transfer-Encoding", "quoted-printable"),
            ],
            body: MIMEEncoding.quotedPrintable(content)
        )
    }

    private func attachmentPart(_ attachment: Attachment) -> Part {
        let filename = MIMEEncoding.filenameParameter(attachment.filename)
        var headers: [(String, String)] = [
            ("Content-Type", "\(attachment.contentType); name=\"\(filename)\""),
            ("Content-Transfer-Encoding", "base64"),
        ]
        if let contentID = attachment.contentID {
            headers.append(("Content-ID", "<\(contentID)>"))
            headers.append(("Content-Disposition", "inline; filename=\"\(filename)\""))
        } else {
            headers.append(("Content-Disposition", "attachment; filename=\"\(filename)\""))
        }
        return Part(headers: headers, body: MIMEEncoding.base64Wrapped(attachment.data))
    }

    private func multipart(_ subtype: String, parts: [Part]) -> Part {
        let boundary = "=_SMTPClient-\(UUID().uuidString)"
        var body = ""
        for part in parts {
            body += "--\(boundary)\r\n"
            body += part.headers.map { "\($0): \($1)" }.joined(separator: "\r\n")
            body += "\r\n\r\n"
            body += part.body
            if !body.hasSuffix("\r\n") {
                body += "\r\n"
            }
        }
        body += "--\(boundary)--\r\n"
        return Part(
            headers: [("Content-Type", "multipart/\(subtype); boundary=\"\(boundary)\"")],
            body: body
        )
    }
}
