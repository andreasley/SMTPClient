/// The SMTP extensions a server advertised in its EHLO reply.
struct SMTPCapabilities: Sendable {

    /// Extension keyword (uppercased) to its parameters,
    /// e.g. `"AUTH": ["PLAIN", "LOGIN"]` or `"SIZE": ["35882577"]`.
    private var extensions: [String: [String]] = [:]

    /// No capabilities (plain HELO session).
    init() {}

    /// Parses the lines of a 250 reply to EHLO. The first line is the
    /// server's greeting and is skipped.
    init(ehloLines: [String]) {
        for line in ehloLines.dropFirst() {
            let parts = line.split(separator: " ")
            guard let keyword = parts.first else {
                continue
            }
            extensions[keyword.uppercased()] = parts.dropFirst().map(String.init)
        }
    }

    func supports(_ keyword: String) -> Bool {
        extensions[keyword.uppercased()] != nil
    }

    var supportsStartTLS: Bool {
        supports("STARTTLS")
    }

    /// The advertised AUTH mechanisms, uppercased.
    var authMechanisms: Set<String> {
        Set((extensions["AUTH"] ?? []).map { $0.uppercased() })
    }
}
