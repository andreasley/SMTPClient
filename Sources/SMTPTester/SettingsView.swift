import SwiftUI

/// The Preferences window: manages the list of SMTP servers. Account
/// passwords are stored in the macOS Keychain, never in the settings file.
struct SettingsView: View {

    @Environment(DataStore.self) private var store
    @State private var selectedServerID: UUID?

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 0) {
            serverList
                .frame(width: 200)

            Divider()

            if let selectedServerID,
               let index = store.servers.firstIndex(where: { $0.id == selectedServerID }) {
                ServerEditorView(server: $store.servers[index])
                    .id(selectedServerID)
            } else {
                Text("Select a server")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 680, height: 420)
        .onAppear {
            selectedServerID = store.servers.first?.id
        }
    }

    private var serverList: some View {
        VStack(spacing: 0) {
            List(selection: $selectedServerID) {
                ForEach(store.servers) { server in
                    Text(server.name)
                        .tag(server.id)
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 0) {
                Button {
                    selectedServerID = store.newServer().id
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 24)
                }
                .help("Add a server")

                Button {
                    if let selectedServerID {
                        store.deleteServer(id: selectedServerID)
                        self.selectedServerID = store.servers.first?.id
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 24)
                }
                .disabled(selectedServerID == nil)
                .help("Remove the selected server and its Keychain password")

                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(4)
        }
    }
}

struct ServerEditorView: View {

    @Binding var server: SMTPServer
    @State private var password = ""

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $server.name)
                TextField("Host", text: $server.host, prompt: Text("smtp.example.com"))
                TextField("Port", value: $server.port, format: .number.grouping(.never))
                Picker("Encryption", selection: $server.encryption) {
                    ForEach(SMTPServer.EncryptionMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Toggle("Allow untrusted certificates", isOn: $server.allowUntrustedCertificates)
            }

            Section("Account") {
                TextField("Username", text: $server.username)
                SecureField("Password", text: $password)
                Text("The password is stored in the macOS Keychain. Leave the username empty to connect without authentication.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            password = Keychain.password(for: server.id) ?? ""
        }
        .onChange(of: password) { _, newValue in
            Keychain.setPassword(newValue, for: server.id)
        }
    }
}
