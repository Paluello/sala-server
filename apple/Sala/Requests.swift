import SalaKit
import SwiftUI

/// The "In arrivo" tab: what was asked to Sala-server and where it is.
struct RequestsView: View {
    @Environment(AppModel.self) private var model
    @State private var requests: [DownloadRequest] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        Group {
            if model.serverClient == nil {
                ServerConnectView()
            } else {
                List {
                    let alive = requests.filter(\.isAlive)
                    let done = requests.filter { !$0.isAlive }
                    if !alive.isEmpty {
                        Section("In corso") {
                            ForEach(alive) { request in
                                NavigationLink(value: request.id) { RequestRow(request: request) }
                                    .swipeActions { Button("Annulla", role: .destructive) { Task { await act { try await $0.cancel(requestId: request.id) } } } }
                            }
                        }
                    }
                    if !done.isEmpty {
                        Section("Finiti") {
                            ForEach(done.prefix(30)) { request in
                                RequestRow(request: request)
                                    .swipeActions {
                                        if request.state == "failed" {
                                            Button("Riprova") { Task { await act { try await $0.retry(requestId: request.id) } } }.tint(Theme.accent)
                                        }
                                    }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if let error, requests.isEmpty {
                        ErrorBox(message: error) { Task { await load() } }
                    } else if loaded, requests.isEmpty {
                        ContentUnavailableView("Niente in arrivo", systemImage: "tray",
                                               description: Text("I film che aggiungi dalla scheda Aggiungi compaiono qui finché non sono pronti."))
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
            requests = try await client.requests()
            model.activeRequests = requests.filter(\.isAlive).count
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = model.message(for: error)
        }
        loaded = true
    }

    private func act(_ action: (SalaServerClient) async throws -> DownloadRequest) async {
        guard let client = model.serverClient else { return }
        do {
            _ = try await action(client)
            await load()
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct RequestRow: View {
    let request: DownloadRequest

    var body: some View {
        HStack(spacing: 16) {
            RemotePoster(url: request.posterUrl, title: request.title).frame(width: 56)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(request.title).font(.headline).lineLimit(1)
                    if let year = request.year { Text(String(year)).foregroundStyle(Theme.secondaryText) }
                }
                Text(request.stateText)
                    .font(.subheadline)
                    .foregroundStyle(request.state == "needs_pick" ? .orange : request.state == "ready" ? Theme.accent : Theme.secondaryText)
                if request.state == "downloading" {
                    ProgressBar(value: request.progress).frame(maxWidth: 360)
                    Text(detail).font(.caption).foregroundStyle(Theme.secondaryText)
                }
                if let message = request.message, !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var detail: String {
        var parts: [String] = []
        if let peers = request.peers, peers > 0 { parts.append("Lo ricevi da \(peers) persone") }
        if let rate = request.downloadRate, rate > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
        }
        if let size = request.sizeBytes, size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return parts.joined(separator: " · ")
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
                    Text(message).foregroundStyle(Theme.secondaryText)
                }
                if request.state == "needs_pick" {
                    Section("Copie trovate") {
                        ForEach(request.copies ?? []) { copy in
                            Button { Task { await pick(copy) } } label: { CopyRow(copy: copy) }
                                .buttonStyle(.plain)
                        }
                    }
                } else {
                    RequestRow(request: request)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(request?.title ?? "Richiesta")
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
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.headline)
                Spacer()
                if let size = copy.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(Theme.secondaryText)
                }
            }
            Text(copy.title).font(.caption.monospaced()).foregroundStyle(Theme.secondaryText).lineLimit(1)
            if let reasons = copy.reasons, !reasons.isEmpty {
                Label(reasons.joined(separator: " · "), systemImage: "checkmark").font(.caption).foregroundStyle(Theme.accent)
            }
            if let problems = copy.problems, !problems.isEmpty {
                Label(problems.joined(separator: " · "), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
