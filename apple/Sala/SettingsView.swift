import SalaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var serverState = "…"

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Account") {
                LabeledContent("Utente", value: model.session?.userName ?? "-")
                LabeledContent("Server", value: model.session?.baseURL.absoluteString ?? "-")
                Button("Esci", role: .destructive) { model.logout() }
            }
            Section {
                Picker("Player", selection: $model.playerPreference) {
                    ForEach(PlayerPreference.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Riproduzione")
            } footer: {
                Text("Automatico usa il player di sistema per i file MP4 e VLC per MKV, audio DTS o TrueHD e sottotitoli in immagini. Il file arriva così com'è dal server, senza conversioni.")
            }
            Section {
                if let server = model.salaServer {
                    LabeledContent("Indirizzo", value: server.baseURL.absoluteString)
                    LabeledContent("Stato", value: serverState)
                    Button("Scollega Sala-server", role: .destructive) { model.disconnectServer() }
                } else {
                    Text("Non collegato. Collegalo dalla scheda Aggiungi.").foregroundStyle(Theme.secondaryText)
                }
            } header: {
                Text("Sala-server")
            } footer: {
                Text("Sala-server trova i film nuovi, li scarica da chi li condivide e li sistema in Jellyfin. Le impostazioni (lingue, fonti, VPN) si cambiano dalla sua pagina web.")
            }
            Section {
                LabeledContent("Versione", value: AppModel.appVersion)
            }
        }
        .navigationTitle("Impostazioni")
        .task(id: model.salaServer?.baseURL) {
            guard let client = model.serverClient else { return }
            if let health = try? await client.health() {
                serverState = health.problem ?? "Pronto · versione \(health.version)"
            } else {
                serverState = "Non risponde"
            }
        }
    }
}
