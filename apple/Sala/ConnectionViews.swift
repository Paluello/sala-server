import AVFoundation
import SalaKit
import SwiftUI
#if os(iOS)
import VisionKit
#endif

/// Impostazioni › Connessione: how Sala reaches home, and what it does when you are not there.
struct ConnectionView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var working = false
    @State private var error: String?

    private var link: HomeLink { model.link }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Adesso", value: link.text)
                if link.state == .silent || link.state == .offline {
                    Button("Riprova") { link.check() }
                }
            } footer: {
                Text(explanation)
            }
            Section {
                if link.info == nil {
                    NavigationLink("Abbina con il \(PairView.codeName)") { PairView() }
                } else {
                    LabeledContent("Fuori casa", value: "Pronto")
                    Toggle("Qualità automatica fuori casa", isOn: $model.autoQualityAway)
                }
            } footer: {
                Text(link.info == nil
                     ? "Per guardare i tuoi film da fuori serve Sala-server 1.4 sul NAS. Se è già collegato, basta aprire Sala una volta a casa."
                     : "Prima di ogni film Sala misura la velocità e parte dalla qualità che regge, senza superare quella scelta in Impostazioni. La cambi quando vuoi dal player.")
            }
            Section {
                TextField("Indirizzo", text: $address, prompt: Text(verbatim: "http://192.168.1.10:8096"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(save)
                if changed {
                    Button(working ? "Controllo…" : "Salva", action: save).disabled(working)
                }
            } header: {
                Text("Jellyfin a casa")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text("A casa Sala va dritta a questo indirizzo. Per cambiarlo devi essere sulla rete di casa.")
                }
            }
        }
        .navigationTitle("Connessione")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { address = saved }
    }

    private var saved: String {
        guard let url = model.homeSession?.baseURL, !url.isStandIn else { return "" }
        return url.absoluteString
    }

    private var changed: Bool {
        let text = address.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && text != saved
    }

    private var explanation: String {
        switch link.state {
        case .away:
            link.path?.isRelay == true
                ? "Questa rete non lascia passare il collegamento diretto: i film arrivano cifrati attraverso un relay pubblico di iroh, che può essere più lento. La qualità automatica si ferma a 8 Mbps."
                : "Sala è collegata a casa tua con iroh: un collegamento cifrato, senza Tailscale e senza porte aperte."
        case .silent:
            link.info == nil
                ? "Jellyfin non risponde. Se sei fuori casa, abbina Sala-server con il suo \(PairView.codeName)."
                : "Non risponde né Jellyfin né Sala-server. Controlla che il NAS sia acceso."
        case .offline: "Questo dispositivo non ha rete. I film scaricati si guardano lo stesso."
        case .home, .checking: "Sala va dritta a Jellyfin quando risponde, altrimenti passa da Sala-server."
        }
    }

    private func save() {
        guard changed, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.setHomeAddress(address)
                address = saved
            } catch {
                self.error = model.message(for: error)
            }
        }
    }
}

/// Reads the QR of Sala-server's /pair page, or its code pasted. Works from any network.
struct PairView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Opened by a sala://pair link: there is nothing to scan.
    var invite: SalaBridge.PairInvite?
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var lastRead: String?

    #if os(macOS)
    /// A Mac has the page on its own screen: nothing to frame with a camera.
    static let codeName = "codice"
    #else
    static let codeName = "codice QR"
    #endif
    private static let help = "Sul computer di casa apri la pagina di Sala-server, sezione Abbina un dispositivo: è l'indirizzo del NAS con :8585/pair alla fine. Il codice vale 10 minuti e per un solo dispositivo."

    var body: some View {
        Form {
            if invite == nil {
                #if os(iOS)
                Section {
                    QRCamera { read($0) }
                        .frame(height: 320)
                        .listRowInsets(EdgeInsets())
                        .overlay { if working { ProgressView().controlSize(.large) } }
                } footer: {
                    Text(Self.help)
                }
                #endif
                Section {
                    TextField("Incolla il codice", text: $code, axis: .vertical)
                        .lineLimit(1...3)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Abbina") { if let invite = SalaBridge.PairInvite(code) { pair(invite) } }
                        .disabled(SalaBridge.PairInvite(code) == nil || working)
                } header: {
                    #if os(iOS)
                    Text("Oppure con il codice")
                    #endif
                } footer: {
                    #if os(macOS)
                    HStack(spacing: 8) {
                        Text(Self.help)
                        if working { ProgressView().controlSize(.small) }
                    }
                    #endif
                }
            } else if working {
                Section {
                    HStack(spacing: 14) { ProgressView(); Text("Mi collego a Sala-server…") }
                }
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Abbina Sala-server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if invite != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } }
            }
        }
        .task { if let invite { pair(invite) } }
    }

    private func read(_ text: String) {
        guard !working, text != lastRead, let invite = SalaBridge.PairInvite(text) else { return }
        lastRead = text
        pair(invite)
    }

    private func pair(_ invite: SalaBridge.PairInvite) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.pair(invite)
                dismiss()
            } catch let problem as SalaError {
                if case .server = problem {
                    error = problem.message
                } else {
                    error = "Non riesco a raggiungere Sala-server. Controlla che sia acceso e aggiornato alla 1.4, poi riprova con un codice nuovo."
                }
            } catch {
                self.error = "Non riesco a raggiungere Sala-server: \(error.localizedDescription)"
            }
        }
    }
}

#if os(iOS)
/// The camera, or why it is not there.
private struct QRCamera: View {
    let onCode: (String) -> Void
    @State private var asked = AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined

    var body: some View {
        Group {
            if Demo.isOn {
                Color(.tertiarySystemGroupedBackground)
                    .overlay { Image(systemName: "qrcode.viewfinder").font(.system(size: 80)).foregroundStyle(.secondary) }
            } else if !asked {
                Color(.tertiarySystemGroupedBackground).overlay { ProgressView() }
            } else if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
                QRScanner(onCode: onCode)
            } else {
                ContentUnavailableView("Fotocamera non disponibile", systemImage: "camera",
                                       description: Text("Permetti a Sala di usare la fotocamera in Impostazioni, oppure incolla il codice qui sotto."))
            }
        }
        .task {
            guard !asked, !Demo.isOn else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            asked = true
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                if let text = code.payloadStringValue { onCode(text) }
            }
        }
    }
}
#endif
