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
                Picker("Qualità", selection: $model.quality) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        VStack(alignment: .leading) {
                            Text(quality.label)
                            Text(quality.detail).font(.sala(.footnote)).foregroundStyle(Theme.secondaryText)
                        }
                        .tag(quality)
                    }
                }
                .pickerStyle(.inline)
            } header: {
                Text("Riproduzione")
            } footer: {
                Text("Originale manda il file così com'è: la qualità migliore, ma serve una connessione veloce (a casa va bene). Alta, Media e Bassa chiedono a Jellyfin di convertire il film mentre lo guardi: utile fuori casa o con internet lento, ma fa lavorare il NAS. Puoi cambiarla anche dal player.")
            }
            if AppModel.hasHall {
                Section("Sala") {
                    Toggle(isOn: $model.aroundHall) {
                        Text("Guarda con la sala intorno")
                        Text("Il film parte con pareti e poltrone attorno, invece che a schermo intero.")
                            .font(.sala(.footnote)).foregroundStyle(Theme.secondaryText)
                    }
                    Toggle(isOn: $model.hallFollows) {
                        Text("La sala si muove con te")
                        Text("La vista si sposta un poco quando inclini l'iPad.").font(.sala(.footnote)).foregroundStyle(Theme.secondaryText)
                    }
                    Button("Rivedi il sipario") {
                        model.tab = .home
                        model.curtainAgain += 1
                    }
                }
            }
            Section {
                NavigationLink {
                    DownloadsView()
                } label: {
                    LabeledContent("Film scaricati", value: Downloads.shared.ready.isEmpty ? "Nessuno" : "\(Downloads.shared.ready.count)")
                }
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
        .scrollContentBackground(.hidden)
        .background(Theme.background)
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
