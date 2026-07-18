import Foundation

/// A file attached to an ``Email``.
public struct Attachment: Sendable {

    /// The filename presented to the recipient, e.g. `report.pdf`.
    public var filename: String

    /// The MIME type of the content, e.g. `application/pdf` or `image/png`.
    public var contentType: String

    /// The raw file content. It is base64-encoded when the message is rendered.
    public var data: Data

    /// If set, the attachment is embedded inline (e.g. an image referenced
    /// from an HTML body via `<img src="cid:...">`) instead of being listed
    /// as a downloadable attachment.
    public var contentID: String?

    /// Whether this attachment is embedded inline in the message body.
    public var isInline: Bool {
        contentID != nil
    }

    public init(filename: String, contentType: String, data: Data, contentID: String? = nil) {
        self.filename = filename
        self.contentType = contentType
        self.data = data
        self.contentID = contentID
    }

    /// Creates an inline attachment that an HTML body can reference via
    /// `<img src="cid:contentID">`.
    public static func inline(filename: String, contentType: String, data: Data, contentID: String) -> Attachment {
        Attachment(filename: filename, contentType: contentType, data: data, contentID: contentID)
    }
}
