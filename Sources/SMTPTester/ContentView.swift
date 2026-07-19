import SwiftUI

struct ContentView: View {

    @Environment(DataStore.self) private var store
    @State private var selectedMessageID: UUID?

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            List(selection: $selectedMessageID) {
                ForEach(store.messages) { message in
                    MessageRow(message: message)
                        .tag(message.id)
                        .contextMenu {
                            Button("Duplicate") {
                                selectedMessageID = store.duplicate(message).id
                            }
                            Button("Delete", role: .destructive) {
                                if selectedMessageID == message.id {
                                    selectedMessageID = nil
                                }
                                store.deleteMessage(id: message.id)
                            }
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280)
            .toolbar {
                ToolbarItem {
                    Button {
                        selectedMessageID = store.newMessage().id
                    } label: {
                        Label("New Message", systemImage: "square.and.pencil")
                    }
                    .help("Compose a new message")
                }
            }
        } detail: {
            if let selectedMessageID,
               let index = store.messages.firstIndex(where: { $0.id == selectedMessageID }) {
                MessageDetailView(message: $store.messages[index])
                    .id(selectedMessageID)
            } else {
                Text("No Message Selected")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct MessageRow: View {

    let message: Message

    var body: some View {
        HStack(alignment: .top) {
            statusIcon
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                if message.subject.isEmpty {
                    Text("No Subject")
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    Text(message.subject)
                        .lineLimit(1)
                }
                Text(message.to.isEmpty ? "No recipient" : message.to)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(message.date, format: .dateTime.day().month().year().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch message.status {
        case .draft:
            Image(systemName: "pencil.circle")
                .foregroundStyle(.secondary)
        case .sending:
            ProgressView()
                .controlSize(.small)
        case .sent:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
