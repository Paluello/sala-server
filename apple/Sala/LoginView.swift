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

    enum Field { case address, username, password }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sala")
                        .font(.system(size: 44, weight: .bold))
                    Text("Entra con il tuo account Jellyfin per vedere i tuoi film.")
                        .foregroundStyle(Theme.secondaryText)
                }

                VStack(spacing: 12) {
                    field("Indirizzo del server", text: $address, hint: "es. 192.168.1.171:8899")
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .focused($focus, equals: .address)
                        .submitLabel(.next)
                        .onSubmit { focus = .username }
                    field("Nome utente", text: $username)
                        .textContentType(.username)
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(submit)
                        .padding(14)
                        .background(Theme.panel, in: .rect(cornerRadius: 12))
                }

                if let error {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                        if !details.isEmpty {
                            Text("Dettagli: \(details)")
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                }

                Button(action: submit) {
                    HStack {
                        if working { ProgressView().tint(.black) }
                        Text(working ? "Mi collego…" : "Entra").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .disabled(working || address.isEmpty || username.isEmpty)
            }
            .frame(maxWidth: 420)
            .padding(32)
        }
        .onAppear { focus = address.isEmpty ? .address : .password }
    }

    private func field(_ title: String, text: Binding<String>, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(title, text: text, prompt: Text(hint ?? title))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(14)
                .background(Theme.panel, in: .rect(cornerRadius: 12))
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
                try await model.login(address: address, username: username, password: password)
                password = ""
            } catch {
                self.error = model.message(for: error)
                details = ConnectLog.text
            }
        }
    }
}
