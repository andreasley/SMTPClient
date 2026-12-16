import Foundation

/// Converts internationalised domain names (e.g. `bücher.de`) to the ASCII
/// form used on the wire (`xn--bcher-kva.de`).
///
/// This is a deliberately strict subset of UTS #46 / IDNA2008 that needs no
/// Unicode data tables beyond what the standard library and Foundation
/// provide, so it behaves the same on Apple platforms and Linux:
///
/// - Mapping: compatibility normalisation (NFKC), lowercasing, then NFC.
///   `ß` and final sigma are kept as they are (non-transitional processing,
///   matching IDNA2008 and current browsers).
/// - Validation: labels may contain letters, combining marks, digits and
///   hyphens only. Symbols, punctuation, emoji, and invisible characters
///   are rejected, which is stricter than the standards in a few corners.
/// - Not checked: the Bidi rule (RFC 5893) and the contextual rules for
///   joiners. A label violating them is still encoded; such a domain cannot
///   be registered, so the mail simply would not be deliverable.
///
/// Whatever the input, the output consists of ASCII letters, digits, hyphens
/// and dots only.
enum IDNA {

    struct Failure: Error, Equatable {
        /// Completes the sentence "The email address is invalid: ...".
        let reason: String
    }

    /// The prefix marking an encoded label ("A-label").
    static let aceprefix = "xn--"

    /// The longest label allowed in DNS, in bytes.
    static let maximumLabelLength = 63

    /// Returns the ASCII form of a domain. Labels that are already ASCII are
    /// passed through (lowercased if the domain needed conversion at all) and
    /// are not validated here.
    static func asciiDomain(_ domain: String) throws(Failure) -> String {
        guard !domain.utf8.allSatisfy({ $0 < 0x80 }) else {
            return domain
        }
        let labels = mapped(domain).unicodeScalars
            .split(separator: ".", omittingEmptySubsequences: false)
        var asciiLabels: [String] = []
        asciiLabels.reserveCapacity(labels.count)
        for label in labels {
            asciiLabels.append(try asciiLabel(Array(label)))
        }
        return asciiLabels.joined(separator: ".")
    }

    /// Applies the UTS #46-style mapping: unifies dot variants, folds
    /// compatibility characters and case, and normalises to NFC.
    private static func mapped(_ domain: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in domain.precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar {
            case "\u{3002}", "\u{FF0E}", "\u{FF61}":
                // Ideographic and fullwidth full stops separate labels too.
                scalars.append(".")
            default:
                // Per-scalar lowercasing is context-free, unlike
                // `String.lowercased()` (which special-cases final sigma).
                scalars.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
            }
        }
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    private static func asciiLabel(_ label: [Unicode.Scalar]) throws(Failure) -> String {
        guard label.contains(where: { !$0.isASCII }) else {
            return String(String.UnicodeScalarView(label))
        }
        // Bounding the input also keeps the encoder's arithmetic far away
        // from overflow.
        guard label.count <= maximumLabelLength else {
            throw Failure(reason: "a domain label exceeds 63 characters")
        }
        guard label.first != "-", label.last != "-" else {
            throw Failure(reason: "a domain label starts or ends with a hyphen")
        }
        guard !(label.count >= 4 && label[2] == "-" && label[3] == "-") else {
            throw Failure(reason: "a domain label has hyphens in its third and fourth position")
        }
        if let first = label.first, isCombiningMark(first) {
            throw Failure(reason: "a domain label starts with a combining mark")
        }
        guard label.allSatisfy(isAllowed) else {
            throw Failure(reason: "the domain contains an unsupported character")
        }
        guard let encoded = punycode(label) else {
            throw Failure(reason: "a domain label cannot be encoded")
        }
        let result = aceprefix + encoded
        guard result.utf8.count <= maximumLabelLength else {
            throw Failure(reason: "a domain label exceeds 63 characters once encoded")
        }
        return result
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }

    /// Whether a (mapped) scalar may appear in an internationalised label.
    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            switch scalar {
            case "a"..."z", "0"..."9", "-":
                return true
            default:
                return false
            }
        }
        guard !scalar.properties.isDefaultIgnorableCodePoint else {
            return false
        }
        switch scalar.properties.generalCategory {
        case .lowercaseLetter, .otherLetter, .modifierLetter, .nonspacingMark, .spacingMark, .decimalNumber:
            return true
        default:
            return false
        }
    }

    // MARK: Punycode (RFC 3492)

    private static let base = 36
    private static let tMin = 1
    private static let tMax = 26
    private static let skew = 38
    private static let damp = 700
    private static let initialBias = 72
    private static let initialN = 128

    /// Encodes a sequence of scalars as Punycode (without the `xn--` prefix).
    /// Returns `nil` for input too long to be a DNS label.
    static func punycode(_ input: [Unicode.Scalar]) -> String? {
        guard input.count <= maximumLabelLength else {
            return nil
        }
        let basic = input.filter(\.isASCII)
        var output = String(String.UnicodeScalarView(basic))
        if !basic.isEmpty {
            output.append("-")
        }
        var handled = basic.count
        var n = initialN
        var delta = 0
        var bias = initialBias
        while handled < input.count {
            // The smallest code point not handled yet.
            guard let next = input.lazy.map({ Int($0.value) }).filter({ $0 >= n }).min() else {
                return nil
            }
            delta += (next - n) * (handled + 1)
            n = next
            for scalar in input {
                let codePoint = Int(scalar.value)
                if codePoint < n {
                    delta += 1
                } else if codePoint == n {
                    // Emit delta as a generalised variable-length integer.
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t {
                            break
                        }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adaptedBias(delta: delta, pointCount: handled + 1, isFirst: handled == basic.count)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return output
    }

    /// Maps 0...25 to `a`...`z` and 26...35 to `0`...`9`.
    private static func digit(_ value: Int) -> Character {
        let clamped = UInt8(min(max(value, 0), base - 1))
        let ascii = clamped < 26 ? UInt8(ascii: "a") + clamped : UInt8(ascii: "0") + (clamped - 26)
        return Character(Unicode.Scalar(ascii))
    }

    private static func adaptedBias(delta: Int, pointCount: Int, isFirst: Bool) -> Int {
        var delta = isFirst ? delta / damp : delta / 2
        delta += delta / max(pointCount, 1)
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}
