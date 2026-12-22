import SalaKit
import SwiftUI

/// Laid out like the system's own Settings: short rows that open, and an explanation under each group.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var state = ServerState.checking

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                NavigationLink {
                    AccountView()
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 50))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.session?.userName ?? "Account").font(.title3.weight(.medium))
                            Text("Account Jellyfin").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Picker(selection: $model.quality) {
                    ForEach(StreamQuality.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    SettingsLabel("Qualità", icon: "sparkles.tv", color: .blue)
                }
                NavigationLink {
                    DownloadsView()
                } label: {
                    LabeledContent {
                        Text(Downloads.shared.ready.isEmpty ? "Nessuno" : "\(Downloads.shared.ready.count)")
                    } label: {
                        SettingsLabel("Film scaricati", icon: "arrow.down.to.line", color: .green)
                    }
                }
            } footer: {
                Text("\(model.quality.label): \(model.quality.detail). Originale è la migliore e a casa va bene; le altre fanno convertire il film a Jellyfin, utili con internet lento.")
            }
            if AppModel.hasHall {
                Section {
                    Toggle(isOn: $model.aroundHall) { SettingsLabel("Guarda in sala", icon: "chair.lounge.fill", color: .red) }
                    Toggle(isOn: $model.hallFollows) { SettingsLabel("Segui i movimenti dell'iPad", icon: "gyroscope", color: .orange) }
                    Button("Rivedi il sipario") {
                        model.tab = .home
                        model.curtainAgain += 1
                    }
                } footer: {
                    Text("Con Guarda in sala il film parte con pareti e poltrone attorno, invece che a schermo intero.")
                }
            }
            Section {
                NavigationLink {
                    if model.salaServer == nil { ServerConnectView().navigationTitle("Sala-server").navigationBarTitleDisplayMode(.inline) } else { ServerView(state: state) }
                } label: {
                    LabeledContent {
                        Text(model.salaServer == nil ? "Non collegato" : state.short)
                    } label: {
                        SettingsLabel("Sala-server", icon: "externaldrive.fill", color: .gray)
                    }
                }
            } footer: {
                Text("Trova i film nuovi e li aggiunge alla tua libreria.")
            }
            Section {
                LabeledContent("Versione", value: AppModel.appVersion)
            }
        }
        .navigationTitle("Impostazioni")
        .task(id: model.salaServer?.baseURL) {
            guard let client = model.serverClient else { return }
            state = .checking
            if let health = try? await client.health() {
                state = health.problem.map(ServerState.problem) ?? .ready(health.version)
            } else {
                state = .silent
            }
        }
    }
}

enum ServerState {
    case checking, silent, problem(String), ready(String)

    var short: String {
        switch self {
        case .checking: ""
        case .silent: "Non risponde"
        case .problem: "Da controllare"
        case .ready: "Pronto"
        }
    }

    var long: String {
        switch self {
        case .problem(let text): text
        case .ready(let version): "Pronto, versione \(version)"
        default: short
        }
    }
}

/// A row's name beside its small coloured square, as in the system's Settings.
struct SettingsLabel: View {
    let title: String
    let icon: String
    let color: Color

    init(_ title: String, icon: String, color: Color) {
        self.title = title
        self.icon = icon
        self.color = color
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(color.gradient, in: .rect(cornerRadius: 7))
        }
    }
}

struct AccountView: View {
    @Environment(AppModel.self) private var model
    @State private var leaving = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Utente", value: model.session?.userName ?? "-")
                LabeledContent("Server", value: model.session?.baseURL.absoluteString ?? "-")
            }
            Section {
                Button("Esci", role: .destructive) { leaving = true }
                    .confirmationDialog("Uscire da Sala?", isPresented: $leaving, titleVisibility: .visible) {
                        Button("Esci", role: .destructive) { model.logout() }
                    }
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ServerView: View {
    @Environment(AppModel.self) private var model
    let state: ServerState

    var body: some View {
        Form {
            Section {
                LabeledContent("Indirizzo", value: model.salaServer?.baseURL.absoluteString ?? "-")
                LabeledContent("Stato", value: state.long)
            } footer: {
                Text("Sala-server trova i film nuovi, li scarica da chi li condivide e li sistema in Jellyfin. Lingue, fonti e VPN si cambiano dalla sua pagina web.")
            }
            Section {
                Button("Scollega", role: .destructive) { model.disconnectServer() }
            }
        }
        .navigationTitle("Sala-server")
        .navigationBarTitleDisplayMode(.inline)
    }
}
