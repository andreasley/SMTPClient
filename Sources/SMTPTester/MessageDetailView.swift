import SwiftUI

/// Shows a single message: an editable compose form while it is a draft
/// (or failed), a read-only rendition once it has been sent, and the SMTP
/// transaction log of the last send attempt.
struct MessageDetailView: View {

    @Binding var message: Message
    @Environment(DataStore.self) private var store

    var body: some View {
        VSplitView {
            Group {
                if message.isEditable {
                    editor
                } else {
                    readOnlyView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            TransactionLogView(log: message.transactionLog)
                .frame(minHeight: 120, idealHeight: 180)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    store.send(messageID: message.id)
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                }
                .disabled(!message.isEditable || message.serverID == nil)
                .help("Send this message")
            }
        }
    }

    // MARK: Compose form

    private var editor: some View {
        VStack(spacing: 0) {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    fieldLabel("Server")
                    Picker("Server", selection: $message.serverID) {
                        Text("None").tag(UUID?.none)
                        ForEach(store.servers) { server in
                            Text(serverLabel(for: server)).tag(UUID?.some(server.id))
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    fieldLabel("From")
                    TextField("Alice <alice@example.com>", text: $message.from)
                }
                GridRow {
                    fieldLabel("To")
                    TextField("bob@example.com, carol@example.com", text: $message.to)
                }
                GridRow {
                    fieldLabel("Cc")
                    TextField("", text: $message.cc)
                }
                GridRow {
                    fieldLabel("Subject")
                    TextField("", text: $message.subject)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding()

            if let errorDescription = message.errorDescription {
                errorBanner(errorDescription)
            }

            Divider()

            TextEditor(text: $message.body)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private func serverLabel(for server: SMTPServer) -> String {
        server.host.isEmpty ? server.name : "\(server.name) (\(server.host))"
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(.red.opacity(0.1))
    }

    // MARK: Read-only view

    private var readOnlyView: some View {
        VStack(spacing: 0) {
            Grid(alignment: .leading, verticalSpacing: 4) {
                headerRow("From", message.from)
                headerRow("To", message.to)
                if !message.cc.isEmpty {
                    headerRow("Cc", message.cc)
                }
                headerRow("Subject", message.subject)
                headerRow("Sent", message.date.formatted(date: .abbreviated, time: .shortened))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()

            Divider()

            ScrollView {
                Text(message.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    private func headerRow(_ label: String, _ value: String) -> GridRow<some View> {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
        }
    }
}

// MARK: Transaction log

struct TransactionLogView: View {

    let log: [TransactionLogLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("SMTP Transaction Log")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

            Divider()

            if log.isEmpty {
                Text("The transaction log appears here when the message is sent.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            logText
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear
                                .frame(height: 1)
                                .id("bottom")
                        }
                        .padding(8)
                    }
                    .onChange(of: log.count) { _, _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var logText: Text {
        log.indices.reduce(Text("")) { result, index in
            let line = log[index]
            let arrow = Text(line.isFromClient ? "→" : "←")
                .foregroundColor(line.isFromClient ? .blue : .green)
            let content = Text(" " + line.text)
                .foregroundColor(line.isFromClient ? Color.primary : Color.secondary)
            let row = arrow + content
            return index == 0 ? row : result + Text("\n") + row
        }
    }
}
