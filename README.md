# SMTPClient

A modern Swift SMTP client for sending email, built on [SwiftNIO](https://github.com/apple/swift-nio) with a fully `async`/`await`-based API.

```swift
import SMTPClient

let configuration = SMTPConfiguration(
    host: "smtp.example.com",
    credentials: .init(username: "alice", password: "secret")
)

let email = Email(
    from: try EmailAddress("alice@example.com", name: "Alice"),
    to: ["bob@example.com"],
    subject: "Hello",
    body: .plain("Hi Bob!")
)

try await SMTPClient.send(email, configuration: configuration)
```

## Features

- **Modern concurrency** — `async`/`await` API built as a Swift actor, `Sendable` throughout, compiled with Swift 6 language features.
- **Encryption** — implicit TLS (port 465), STARTTLS (port 587), opportunistic STARTTLS, or plaintext for local testing. Sensible default ports are derived from the chosen encryption mode.
- **Authentication** — `PLAIN`, `LOGIN` and `CRAM-MD5`, selected automatically based on what the server advertises (or forced explicitly). Credentials are never sent over an unencrypted connection unless you opt in with `allowPlaintextAuthentication`.
- **MIME rendering** — plain-text, HTML, or `multipart/alternative` bodies; file attachments; inline attachments referenced from HTML via `cid:`; quoted-printable and base64 transfer encoding; RFC 2047 encoding for non-ASCII subjects and display names.
- **Correct Bcc handling** — `bcc` recipients are included in the SMTP envelope but never appear in the message headers.
- **Address validation** — `EmailAddress` validates addresses and display names on creation, preventing malformed envelopes and header injection.
- **Connection reuse** — send a single message with a one-shot call, or keep a connection open to send several messages in a row.
- **Transaction logging** — an optional log handler receives every command and reply, with credentials automatically redacted.
- **Typed errors** — `SMTPError` distinguishes timeouts, rejected recipients, failed authentication, unexpected responses, and more.
- **Configurable timeouts** — separate connection and per-command timeouts, plus an opt-in for self-signed certificates when testing.

## Compatibility

- **Swift:** 6.3 or later
- **Platforms:** macOS 14+, iOS 16+; Linux should work as well, since all dependencies ([swift-nio](https://github.com/apple/swift-nio), [swift-nio-ssl](https://github.com/apple/swift-nio-ssl), [swift-crypto](https://github.com/apple/swift-crypto)) are cross-platform
- **Servers:** speaks ESMTP (`EHLO`) and falls back to `HELO` for very old servers

## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/andreasley/SMTPClient.git", branch: "main")
]
```

Then add `SMTPClient` to your target's dependencies:

```swift
.target(
    name: "YourApp",
    dependencies: ["SMTPClient"]
)
```

## Usage

### Configuration

```swift
let configuration = SMTPConfiguration(
    host: "smtp.example.com",
    port: nil,                        // derived from encryption if nil: 465 / 587 / 25
    encryption: .startTLS,            // .tls, .startTLS, .startTLSIfAvailable, .plaintext
    credentials: .init(
        username: "alice",
        password: "secret",
        mechanism: nil                // nil = pick automatically; or .plain / .login / .cramMD5
    ),
    connectionTimeout: .seconds(30),
    commandTimeout: .seconds(60)
)
```

### Sending a single email

```swift
try await SMTPClient.send(email, configuration: configuration)
```

This connects, authenticates, sends the message, and closes the connection.

### Sending multiple emails over one connection

```swift
let client = try await SMTPClient.connect(configuration: configuration)
for email in emails {
    try await client.send(email)
}
try await client.close()
```

### HTML bodies and attachments

```swift
let email = Email(
    from: try EmailAddress("alice@example.com", name: "Alice"),
    to: [try EmailAddress("bob@example.com", name: "Bob")],
    cc: ["carol@example.com"],
    bcc: ["archive@example.com"],     // never appears in the message headers
    replyTo: ["support@example.com"],
    subject: "Monthly report",
    body: .alternative(
        plain: "See the attached report.",
        html: #"<p>See the attached report.</p><img src="cid:logo">"#
    ),
    attachments: [
        Attachment(filename: "report.pdf", contentType: "application/pdf", data: pdfData),
        .inline(filename: "logo.png", contentType: "image/png", data: logoData, contentID: "logo")
    ],
    additionalHeaders: ["X-Priority": "1"]
)
```

### Email addresses

`EmailAddress` is validated on creation. Use the throwing initializer for untrusted input; string literals are convenient for addresses known at compile time (an invalid literal traps at runtime):

```swift
let recipient: EmailAddress = "bob@example.com"
let sender = try EmailAddress(userProvidedAddress, name: "Alice Adams")
```

### Logging the SMTP transaction

```swift
var configuration = SMTPConfiguration(host: "smtp.example.com")
configuration.logHandler = { entry in
    print("\(entry.direction == .client ? "C:" : "S:") \(entry.text)")
}
```

Credentials are redacted and message content is summarized, so the log is safe to display or store.

### Error handling

All failures throw `SMTPError`, which is `Equatable` and has human-readable descriptions:

```swift
do {
    try await SMTPClient.send(email, configuration: configuration)
} catch SMTPError.authenticationFailed(let code, let message) {
    print("Login failed (\(code)): \(message)")
} catch SMTPError.recipientRejected(let address, _, let message) {
    print("Recipient \(address) rejected: \(message)")
}
```

## SMTPTester

The package includes **SMTPTester**, a small SwiftUI app for trying out the library against a real server. It lets you configure a connection (credentials are stored in the Keychain), compose test messages, and inspect the full SMTP transaction log.

## Drawbacks and limitations

- **Sending only** — this is an SMTP submission client; it cannot receive or fetch mail (no IMAP/POP3).
- **No OAuth support** — only password-based mechanisms (`PLAIN`, `LOGIN`, `CRAM-MD5`); servers that require `XOAUTH2` (e.g. Gmail without app passwords) are not supported.
- **No internationalized local parts** — the part before the `@` must be ASCII (no `SMTPUTF8`); internationalized domains are supported. Quoted local parts like `"john doe"@example.com` are not supported. Display names, subjects, and bodies may contain any Unicode text.
- **Messages are built in memory** — attachments are base64-encoded into a single string before sending, so very large attachments increase memory usage; there is no streaming.
- **No delivery management** — no connection pooling, automatic retries, rate limiting, or queueing; higher-level delivery logic is left to the caller.
- **No message signing or encryption** — DKIM, S/MIME, and PGP are out of scope.
- **CRAM-MD5 is legacy** — it is provided for compatibility with older servers and relies on MD5; prefer `PLAIN` or `LOGIN` over an encrypted connection.

## License

Licensed under the [Apache License, Version 2.0](LICENSE.txt). See [NOTICE.txt](NOTICE.txt) for attribution notices.
