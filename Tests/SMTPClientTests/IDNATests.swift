import Testing
@testable import SMTPClient

@Suite("Internationalised domains")
struct IDNATests {

    // Expected values were produced with an independent Punycode
    // implementation (Python's `punycode` codec).
    @Test(arguments: [
        ("bücher", "bcher-kva"),
        ("münchen", "mnchen-3ya"),
        ("schönenberger", "schnenberger-6ib"),
        ("straße", "strae-oqa"),
        ("faß", "fa-hia"),
        ("例え", "r8jz45g"),
        ("пример", "e1afmkfd"),
        ("рф", "p1ai"),
        ("中国", "fiqs8s"),
        // RFC 3492, section 7.1 (L); basic code points keep their case.
        ("3年B組金八先生", "3B-ww4c5e180e575a65lsy2b"),
        (String(repeating: "ü", count: 20), "tdaaaaaaaaaaaaaaaaaaaa"),
    ])
    func encodesPunycode(input: String, expected: String) {
        #expect(IDNA.punycode(Array(input.unicodeScalars)) == expected)
    }

    @Test func punycodeRejectsOverlongInput() {
        let scalars = Array(String(repeating: "ü", count: IDNA.maximumLabelLength + 1).unicodeScalars)
        #expect(IDNA.punycode(scalars) == nil)
    }

    @Test(arguments: [
        ("example.com", "example.com"),
        // ASCII-only domains are passed through untouched.
        ("Example.COM", "Example.COM"),
        ("bücher.de", "xn--bcher-kva.de"),
        ("schönenberger.ch", "xn--schnenberger-6ib.ch"),
        ("mail.münchen.de", "mail.xn--mnchen-3ya.de"),
        ("пример.рф", "xn--e1afmkfd.xn--p1ai"),
        ("例え.jp", "xn--r8jz45g.jp"),
        // Case is folded.
        ("BÜCHER.DE", "xn--bcher-kva.de"),
        // A decomposed "ü" (u + combining diaeresis) is the same domain.
        ("bu\u{308}cher.de", "xn--bcher-kva.de"),
        // ß is kept rather than turned into "ss".
        ("straße.de", "xn--strae-oqa.de"),
        // Final sigma is not special-cased by lowercasing.
        ("ΟΔΟΣ.gr", "xn--pxavbq.gr"),
        // Ideographic and fullwidth full stops separate labels.
        ("例え。jp", "xn--r8jz45g.jp"),
        ("例え．jp", "xn--r8jz45g.jp"),
        // Fullwidth letters fold to ASCII.
        ("ｅｘａｍｐｌｅ.com", "example.com"),
        // An existing A-label is left alone.
        ("xn--bcher-kva.de", "xn--bcher-kva.de"),
        // The longest label that still fits once encoded.
        (String(repeating: "ü", count: 57) + ".de", "xn--td" + String(repeating: "a", count: 57) + ".de"),
    ])
    func convertsDomainToASCII(domain: String, expected: String) throws {
        #expect(try IDNA.asciiDomain(domain) == expected)
    }

    @Test(arguments: [
        "bü cher.de",                               // space
        "☃.net",                                    // symbol
        "😀.com",                                   // emoji
        "bü_cher.de",                               // underscore
        "bü!cher.de",                               // punctuation
        "-bü.de",                                   // leading hyphen
        "bü-.de",                                   // trailing hyphen
        "bü--cher.de",                              // hyphens in positions 3 and 4
        "\u{308}bc.de",                             // leading combining mark
        "bu\u{200D}chér.de",                        // zero-width joiner
        "bü\u{AD}cher.de",                          // soft hyphen (invisible)
        "bü\u{202E}cher.de",                        // right-to-left override
        "bü\r\ncher.de",                            // line break
        String(repeating: "ü", count: 58) + ".de",  // too long once encoded
        String(repeating: "ü", count: 64) + ".de",  // too long
    ])
    func rejectsInvalidInternationalisedDomain(domain: String) {
        #expect(throws: IDNA.Failure.self) {
            try IDNA.asciiDomain(domain)
        }
    }

    @Test(arguments: ["bücher.de", "пример.рф", "例え。jp", "ｅｘａｍｐｌｅ.com", "ΟΔΟΣ.gr", "ａ＠ｂ.com"])
    func outputIsAlwaysPlainASCII(domain: String) throws {
        let ascii = try IDNA.asciiDomain(domain)
        #expect(ascii.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F })
    }

    // MARK: Email addresses

    @Test func addressWithInternationalisedDomainIsStoredInASCIIForm() throws {
        let address = try EmailAddress("tom.mueller@schönenberger.ch", name: "Tom Müller")
        #expect(address.address == "tom.mueller@xn--schnenberger-6ib.ch")
        #expect(MIMEEncoding.formatAddress(address).hasSuffix("<tom.mueller@xn--schnenberger-6ib.ch>"))
    }

    /// Creates an address through the throwing initializer. Writing
    /// `EmailAddress("...")` with a literal would pick the trapping
    /// `init(stringLiteral:)` instead.
    private func address(_ string: String) throws -> EmailAddress {
        try EmailAddress(string)
    }

    @Test func bothSpellingsOfADomainAreEqual() throws {
        #expect(try address("a@bücher.de") == address("a@xn--bcher-kva.de"))
        #expect(try address("a@BÜCHER.de") == address("a@bu\u{308}cher.de"))
    }

    @Test func localPartCaseIsPreserved() throws {
        #expect(try address("Tom.Mueller@Bücher.DE").address == "Tom.Mueller@xn--bcher-kva.de")
    }

    @Test(arguments: [
        "tom.müller@schönenberger.ch",      // non-ASCII local part needs SMTPUTF8
        "tom.müller@example.com",
        "a@bü cher.de",
        "a@☃.net",
        "a@bücher..de",                     // empty label
        "a@.bücher.de",
        "a@bücher.de.",                     // trailing dot
        "a@ｅｘａｍ＞ｐｌｅ.com",              // folds to an ASCII character that is not allowed
        "a@bü\r\nRCPT TO:<spy@example.com", // injection attempt
        "a@" + String(repeating: "ü", count: 58) + ".de",
        "a@" + Array(repeating: String(repeating: "ü", count: 50), count: 5).joined(separator: ".") + ".de",
    ])
    func rejectsInvalidInternationalisedAddress(_ address: String) {
        #expect(throws: SMTPError.self) {
            try EmailAddress(address)
        }
    }
}
