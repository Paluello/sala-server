import SalaKit
import SwiftUI

/// The "In arrivo" tab: what was asked to Sala-server and where it is. A poster lights up from the bottom as its film arrives.
struct RequestsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var requests: [DownloadRequest] = []
    @State private var loaded = false
    @State private var error: String?

    /// The ones that wait for the person come first, then those on their way, then the finished ones.
    private var sorted: [DownloadRequest] {
        func rank(_ r: DownloadRequest) -> Int { r.state == "needs_pick" ? 0 : r.isAlive ? 1 : 2 }
        let list = requests.filter { $0.state != "cancelled" }
        return Array((list.filter { rank($0) == 0 } + list.filter { rank($0) == 1 } + list.filter { rank($0) == 2 }.prefix(20)))
    }

    var body: some View {
        Group {
            if model.serverClient == nil {
                ServerConnectView()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .regular ? 400 : 300), spacing: 36, alignment: .top)],
                              alignment: .leading, spacing: width == .regular ? 36 : 26) {
                        ForEach(sorted) { request in
                            RequestCard(request: request, wide: width == .regular, act: act)
                        }
                    }
                    .padding(.horizontal, PosterGrid.margin(width))
                    .padding(.top, 12)
                    .padding(.bottom, 30)
                }
                .overlay {
                    if let error, requests.isEmpty {
                        ErrorBox(message: error) { Task { await load() } }
                    } else if loaded, sorted.isEmpty {
                        ContentUnavailableView("Niente in arrivo", systemImage: "tray",
                                               description: Text("I film che aggiungi con il + compaiono qui finché non sono pronti."))
                    } else if !loaded {
                        ProgressView()
                    }
                }
                .refreshable { await load() }
                .task(id: model.requestsVersion) {
                    // Every 3 seconds while the tab is open: downloads move.
                    while !Task.isCancelled {
                        await load()
                        try? await Task.sleep(for: .seconds(requests.contains(where: \.isAlive) ? 3 : 15))
                    }
                }
                .navigationDestination(for: Int.self) { PickCopyView(requestId: $0) }
            }
        }
        .background(Theme.background)
        .navigationTitle("In arrivo")
    }

    private func load() async {
        guard let client = model.serverClient else { return }
        do {
            let list = try await client.requests()
            withAnimation(.easeInOut(duration: 0.6)) { requests = list }
            model.noteRequests(list)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = model.message(for: error)
        }
        loaded = true
    }

    private func act(_ action: @escaping (SalaServerClient) async throws -> DownloadRequest) {
        guard let client = model.serverClient else { return }
        Task {
            do {
                _ = try await action(client)
                await load()
            } catch {
                self.error = model.message(for: error)
            }
        }
    }
}

struct RequestCard: View {
    let request: DownloadRequest
    let wide: Bool
    let act: (@escaping (SalaServerClient) async throws -> DownloadRequest) -> Void
    @State private var confirmCancel = false

    /// How much of the poster is lit.
    private var lit: Double {
        switch request.state {
        case "downloading": request.progress
        case "importing", "refreshing", "ready": 1
        default: 0
        }
    }

    var body: some View {
        HStack(spacing: wide ? 24 : 16) {
            RemotePoster(url: request.posterUrl, title: request.title)
                .saturation(0.15)
                .brightness(-0.1)
                .opacity(request.state == "needs_pick" ? 0.65 : 0.4)
                .overlay {
                    RemotePoster(url: request.posterUrl, title: request.title)
                        .mask(alignment: .bottom) {
                            GeometryReader { geo in
                                Rectangle().frame(height: geo.size.height * lit).frame(maxHeight: .infinity, alignment: .bottom)
                            }
                        }
                }
                .overlay {
                    if request.state == "downloading" {
                        GeometryReader { geo in
                            Rectangle().fill(.tint).frame(height: 3).offset(y: geo.size.height * (1 - lit) - 1.5)
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .frame(width: wide ? 190 : 124)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(request.name).font(.title3.weight(.semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if let episodes = request.episodesText {
                    Text(episodes).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if request.state == "downloading" {
                    Text(request.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.largeTitle.bold().monospacedDigit())
                        .contentTransition(.numericText())
                } else {
                    Text(headline).font(.body.weight(.semibold))
                }
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                buttons.padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .confirmationDialog("Annullare \(request.name)?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Annulla la richiesta", role: .destructive) { act { try await $0.cancel(requestId: request.id) } }
            Button("Lascia stare", role: .cancel) {}
        }
    }

    @ViewBuilder private var buttons: some View {
        if request.state == "needs_pick" {
            NavigationLink("Scegli la copia", value: request.id).buttonStyle(.main)
        }
        if request.state == "failed" || (request.isSeason && request.canRetry == true && !request.isAlive) {
            Button("Riprova") { act { try await $0.retry(requestId: request.id) } }.buttonStyle(.main)
        }
        if request.isAlive {
            Button("Annulla") { confirmCancel = true }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(Color.secondary)
        }
    }

    private var headline: String {
        switch request.state {
        case "needs_pick": "Serve una tua scelta"
        case "searching", "queued": "Cerco una copia"
        default: request.stateText
        }
    }

    private var detail: String? {
        if request.state == "downloading" {
            if let seconds = request.secondsLeft {
                let minutes = max(1, Int((seconds / 60).rounded()))
                let one = minutes == 1 || (60..<120).contains(minutes)
                return "\(one ? "Manca" : "Mancano") circa \(Format.duration(Double(minutes * 60)))"
            }
            return request.peers == 0 ? "Aspetto qualcuno che lo condivida" : nil
        }
        if let message = request.message, !message.isEmpty { return message }
        return nil
    }
}

/// When no copy is good enough on its own (say, no Italian audio), the person chooses.
struct PickCopyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let requestId: Int
    @State private var request: DownloadRequest?
    @State private var error: String?

    var body: some View {
        List {
            if let request {
                if let message = request.message, !message.isEmpty {
                    Text(message).foregroundStyle(.secondary)
                }
                if request.state == "needs_pick" {
                    Section("Copie trovate") {
                        ForEach(request.copies ?? []) { copy in
                            Button { Task { await pick(copy) } } label: { CopyRow(copy: copy) }
                                .buttonStyle(.plain)
                        }
                    }
                } else {
                    Text(request.stateText)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        .navigationTitle(request.map { "Scegli la copia di \($0.title)" } ?? "Scegli la copia")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .overlay { if request == nil && error == nil { ProgressView() } }
    }

    private func load() async {
        guard let client = model.serverClient else { return }
        do { request = try await client.request(id: requestId) } catch { self.error = model.message(for: error) }
    }

    private func pick(_ copy: RequestCopy) async {
        guard let client = model.serverClient else { return }
        do {
            request = try await client.pick(requestId: requestId, copyId: copy.id)
            model.requestsVersion += 1
            dismiss()
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct CopyRow: View {
    let copy: RequestCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text([copy.resolution, copy.codec, copy.hdr == true ? "HDR" : nil, copy.audioName.map { "Audio \($0)" }]
                    .compactMap { $0 }.joined(separator: ", "))
                    .font(.headline)
                Spacer()
                if let size = copy.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(.secondary)
                }
            }
            Text(copy.title).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            if let reasons = copy.reasons, !reasons.isEmpty {
                Label(reasons.joined(separator: ", "), systemImage: "checkmark").font(.footnote).foregroundStyle(.tint)
            }
            if let problems = copy.problems, !problems.isEmpty {
                Label(problems.joined(separator: ", "), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
