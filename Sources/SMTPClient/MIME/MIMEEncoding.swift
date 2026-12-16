import Foundation

/// Low-level encoding helpers for building RFC 5322 / MIME messages.
enum MIMEEncoding {

    private static let hexDigits: [Character] = Array("0123456789ABCDEF")

    static func hexByte(_ byte: UInt8) -> String {
        String([hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 0x0F)]])
    }

    // MARK: Quoted-printable (RFC 2045)

    /// Encodes text as quoted-printable with CRLF line endings, soft line
    /// breaks at 76 characters, and encoded trailing whitespace.
    static func quotedPrintable(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var outputLines: [String] = []
        for inputLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var encodedLines: [String] = []
            var current = ""
            for byte in inputLine.utf8 {
                let isPrintable = byte == 9 || byte == 32
                    || (byte >= 33 && byte <= 126 && byte != UInt8(ascii: "="))
                let encoded = isPrintable ? String(UnicodeScalar(byte)) : "=" + hexByte(byte)
                // Keep room for a soft line break ("=") within the 76-char limit.
                if current.count + encoded.count > 73 {
                    encodedLines.append(current + "=")
                    current = ""
                }
                current += encoded
            }
            // Whitespace at the end of a line must be encoded.
            if let last = current.last, last == " " || last == "\t" {
                current.removeLast()
                current += last == " " ? "=20" : "=09"
            }
            encodedLines.append(current)
            outputLines.append(encodedLines.joined(separator: "\r\n"))
        }
        return outputLines.joined(separator: "\r\n")
    }

    // MARK: Base64

    /// Base64-encodes data wrapped at 76 characters per line with CRLF endings.
    static func base64Wrapped(_ data: Data) -> String {
        data.base64EncodedString(options: [
            .lineLength76Characters,
            .endLineWithCarriageReturn,
            .endLineWithLineFeed,
        ])
    }

    // MARK: Header encoding (RFC 2047)

    /// Encodes header text as base64 "encoded words" (`=?UTF-8?B?...?=`),
    /// split into chunks that keep each word within the 75-character limit
    /// and joined with folding whitespace.
    static func encodedWords(_ text: String) -> String {
        guard !text.isEmpty else {
            return ""
        }
        var chunks: [[UInt8]] = []
        var current: [UInt8] = []
        for character in text {
            let bytes = Array(String(character).utf8)
            // 42 raw bytes become 56 base64 chars; plus 12 chars of encoded-word
            // syntax that stays within the 75-char limit per word.
            if !current.isEmpty && current.count + bytes.count > 42 {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: bytes)
        }
        chunks.append(current)
        return chunks
            .map { "=?UTF-8?B?\(Data($0).base64EncodedString())?=" }
            .joined(separator: "\r\n ")
    }

    /// Prepares free text (e.g. a subject) for use in a header: strips line
    /// breaks and applies encoded words when the text is not plain ASCII.
    static func headerText(_ text: String) -> String {
        let sanitized = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        if sanitized.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return sanitized
        }
        return encodedWords(sanitized)
    }

    /// Prepares a filename for use in a quoted MIME parameter.
    static func filenameParameter(_ filename: String) -> String {
        let sanitized = filename
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\"", with: "'")
        if sanitized.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return sanitized
        }
        return encodedWords(sanitized)
    }

    // MARK: Addresses (RFC 5322)

    /// Formats an address for a header, quoting or encoding the display name
    /// as needed, e.g. `Alice <alice@example.com>`.
    static func formatAddress(_ address: EmailAddress) -> String {
        guard let name = address.name, !name.isEmpty else {
            return "<\(address.address)>"
        }
        let displayName: String
        if !name.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            displayName = encodedWords(name)
        } else if name.contains(where: { "()<>[]:;@\\,.\"".contains($0) }) {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            displayName = "\"\(escaped)\""
        } else {
            displayName = name
        }
        return "\(displayName) <\(address.address)>"
    }

    /// Formats an address list, folding each address onto its own line.
    static func formatAddressList(_ addresses: [EmailAddress]) -> String {
        addresses.map(formatAddress).joined(separator: ",\r\n ")
    }

    // MARK: Dates (RFC 5322)

    private static let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let monthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// Formats a date for the `Date` header, always in UTC,
    /// e.g. `Thu, 1 Jan 1970 00:00:00 +0000`.
    static func rfc5322Date(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.weekday, .day, .month, .year, .hour, .minute, .second],
            from: date
        )
        func pad(_ value: Int) -> String {
            value < 10 ? "0\(value)" : "\(value)"
        }
        let day = dayNames[(c.weekday! - 1) % 7]
        let month = monthNames[(c.month! - 1) % 12]
        return "\(day), \(c.day!) \(month) \(c.year!) \(pad(c.hour!)):\(pad(c.minute!)):\(pad(c.second!)) +0000"
    }

    // MARK: DATA transparency (RFC 5321 §4.5.2)

    /// Doubles any dot at the start of a line so the message body cannot
    /// terminate the DATA command early.
    ///
    /// Bare CR and bare LF are converted to CRLF on the way. The renderer
    /// never produces them, but some servers accept them as line endings, so
    /// a stray one followed by a dot could otherwise end the message and
    /// have the rest interpreted as SMTP commands ("SMTP smuggling").
    static func dotStuffed(_ message: String) -> String {
        let cr = UInt8(ascii: "\r")
        let lf = UInt8(ascii: "\n")
        let dot = UInt8(ascii: ".")
        var output: [UInt8] = []
        output.reserveCapacity(message.utf8.count + 64)
        var isAtLineStart = true
        var previousWasCR = false
        for byte in message.utf8 {
            switch byte {
            case cr:
                output.append(cr)
                output.append(lf)
                isAtLineStart = true
                previousWasCR = true
            case lf:
                // The LF of a CRLF pair was already written with its CR.
                if !previousWasCR {
                    output.append(cr)
                    output.append(lf)
                }
                isAtLineStart = true
                previousWasCR = false
            default:
                if isAtLineStart && byte == dot {
                    output.append(dot)
                }
                output.append(byte)
                isAtLineStart = false
                previousWasCR = false
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
