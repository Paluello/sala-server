import SalaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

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
                LabeledContent("Versione", value: AppModel.appVersion)
            } footer: {
                Text("Il collegamento a Sala-server per cercare e scaricare film arriverà in una prossima versione.")
            }
        }
        .navigationTitle("Impostazioni")
    }
}
