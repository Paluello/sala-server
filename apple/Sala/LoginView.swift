import SalaKit
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lastAddress") private var address = ""
    @AppStorage("lastUsername") private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var details = ""
    @FocusState private var focus: Field?

    /// Paired with Sala-server's QR: only the Jellyfin account is missing.
    private var isAway: Bool { model.awaySignIn != nil }

    enum Field { case address, username, password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isAway {
                        Label("Collegato a Sala-server", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("Usa un indirizzo") { model.leaveAwaySignIn() }
                    } else {
                        TextField("Indirizzo del server", text: $address, prompt: Text(verbatim: "http://192.168.1.10:8096"))
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .focused($focus, equals: .address)
                            .submitLabel(.next)
                            .onSubmit { focus = .username }
                    }
                } header: {
                    VStack(spacing: 8) {
                        Text("Sala").font(.largeTitle.bold()).foregroundStyle(.white)
                        Text("I tuoi film, sul grande schermo. Entra con lo stesso account che usi in Jellyfin.")
                            .font(.body)
                            .multilineTextAlignment(.center)
                    }
                    .textCase(nil)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } footer: {
                    Text(isAway ? "Entra con lo stesso account di Jellyfin." : "L'indirizzo di Jellyfin nella rete di casa.")
                }
                Section {
                    TextField("Nome utente", text: $username)
                        .textContentType(.username)
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(submit)
                } footer: {
                    if let error {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            if !details.isEmpty {
                                Text("Dettagli: \(details)").font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                }
                Section {
                    FormButton(title: working ? "Mi collego…" : "Entra", working: working, action: submit)
                        .disabled(working || (!isAway && address.isEmpty) || username.isEmpty)
                }
                if !isAway {
                    Section {
                        NavigationLink {
                            PairView()
                        } label: {
                            SettingsLabel("Non sei a casa?", icon: "qrcode.viewfinder", color: .gray)
                        }
                    } footer: {
                        Text("Se sul NAS hai Sala-server, entri da qualunque rete con il suo \(PairView.codeName).")
                    }
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
            .onAppear { if !Demo.isOn { focus = address.isEmpty ? .address : .password } }
            .onChange(of: isAway) { _, away in if away { focus = username.isEmpty ? .username : .password } }
        }
    }

    private func submit() {
        guard !working else { return }
        working = true
        error = nil
        details = ""
        Task {
            defer { working = false }
            do {
                if isAway {
                    try await model.loginAway(username: username, password: password)
                } else {
                    try await model.login(address: address, username: username, password: password)
                }
                password = ""
            } catch {
                self.error = model.message(for: error)
                details = ConnectLog.text
            }
        }
    }
}
