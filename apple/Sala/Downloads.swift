import Foundation
import Observation
import SalaKit
import SwiftUI

/// The films kept on this device. Each has its folder: the film, its subtitles, its pictures and what Sala knows about it.
/// Downloads go on with the app closed: iOS carries them and wakes Sala when they end.
@MainActor
@Observable
final class Downloads {
    static let shared = Downloads()
    static let sessionId = "me.paluello.sala.films"

    private(set) var films: [SavedFilm] = []
    /// From 0 to 1, for the films still arriving.
    private(set) var progress: [String: Double] = [:]
    private(set) var problems: [String: String] = [:]
    var onCellular: Bool {
        didSet { UserDefaults.standard.set(onCellular, forKey: "downloadOnCellular") }
    }

    /// Called by iOS when it wakes the app for a finished download.
    @ObservationIgnored var wakeDone: (() -> Void)?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var session: URLSession!
    /// Through the bridge: iOS cannot carry these with the app closed, because the way home is inside the app.
    @ObservationIgnored private var bridgeSession: URLSession!
    @ObservationIgnored private var onBridge: Set<String> = []
    /// Films stopped halfway with the app closed, to pick up from there.
    @ObservationIgnored private var halfway: [String: Data] = [:]
    var usesBridge: Bool { !onBridge.isEmpty }

    var ready: [SavedFilm] { films.filter(\.finished) }
    var usedBytes: Int64 { ready.reduce(0) { $0 + $1.bytes } }

    private init() {
        onCellular = UserDefaults.standard.bool(forKey: "downloadOnCellular")
        #if os(macOS)
        let place = "Sala/Films"   // on a Mac that folder belongs to every app
        #else
        let place = "Films"
        #endif
        root = URL.applicationSupportDirectory.appending(path: place, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // These films can always be downloaded again: they must not fill the iCloud backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = root
        try? folder.setResourceValues(values)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        films = folders.compactMap { folder in
            (try? Data(contentsOf: folder.appending(path: "film.json"))).flatMap { try? JSONDecoder().decode(SavedFilm.self, from: $0) }
        }
        .sorted { $0.movie.title < $1.movie.title }

        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        config.sessionSendsLaunchEvents = true
        // A conversion can keep us waiting before the first bytes.
        config.timeoutIntervalForRequest = 300
        let delegate = DownloadDelegate(root: root)
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let bridge = URLSessionConfiguration.default
        bridge.timeoutIntervalForRequest = 300
        bridge.urlCache = nil
        bridgeSession = URLSession(configuration: bridge, delegate: delegate, delegateQueue: nil)
        session.getAllTasks { all in
            let running = all.compactMap { $0 as? URLSessionDownloadTask }
            Task { @MainActor in Downloads.shared.adopt(running) }
        }
    }

    /// Picks up the downloads iOS carried on while the app was closed.
    private func adopt(_ running: [URLSessionDownloadTask]) {
        for task in running {
            guard let id = task.taskDescription else { continue }
            tasks[id] = task
            if progress[id] == nil { progress[id] = 0 }
        }
        for film in films where !film.finished && tasks[film.id] == nil { problems[film.id] = "Il download si è interrotto." }
    }

    func film(_ id: String) -> SavedFilm? { films.first { $0.id == id } }
    func folder(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }

    // MARK: - Asking for a film

    struct NoRoom: LocalizedError {
        let needed: Int64, free: Int64
        var errorDescription: String? {
            "Servono circa \(Self.text(needed)) e ne hai liberi \(Self.text(free)). Libera spazio o scegli una qualità più bassa."
        }
        static func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    }

    func start(_ movie: Movie, quality: StreamQuality, model: AppModel) async {
        problems[movie.id] = nil
        do {
            guard let signedIn = model.session, let client = model.client else { return }
            let full = movie.mediaSources?.isEmpty == false ? movie : try await client.movie(userId: signedIn.userId, id: movie.id)
            let session = model.session ?? signedIn, away = model.link.isAway
            guard let source = full.mediaSources?.first else { throw AppModel.NoFile() }
            if let needed = source.expectedBytes(quality: quality, seconds: full.durationSeconds),
               let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
               free < needed + 500_000_000 {
                throw NoRoom(needed: needed, free: free)
            }
            let audio = source.audio.first { $0.isDefault == true }?.index ?? source.audio.first?.index
            var film = SavedFilm(movie: full, source: quality.isConverted ? source.converted(audio: audio) : source, quality: quality)
            film.bytes = source.expectedBytes(quality: quality, seconds: full.durationSeconds) ?? 0
            remove(movie.id)
            try FileManager.default.createDirectory(at: folder(movie.id), withIntermediateDirectories: true)
            save(film)
            films.append(film)
            films.sort { $0.movie.title < $1.movie.title }

            var request = URLRequest(url: JellyfinURLs.download(session: session, deviceId: model.identity.deviceId, itemId: movie.id, source: source,
                                                                quality: quality, playSessionId: UUID().uuidString, audioStreamIndex: audio))
            request.allowsCellularAccess = onCellular
            let task = (away ? bridgeSession : self.session).downloadTask(with: request)
            if away { onBridge.insert(movie.id) }
            task.taskDescription = movie.id
            task.countOfBytesClientExpectsToReceive = film.bytes > 0 ? film.bytes : NSURLSessionTransferSizeUnknown
            tasks[movie.id] = task
            progress[movie.id] = 0
            task.resume()
            await saveSides(film, model: model, session: session)
        } catch {
            problems[movie.id] = model.message(for: error)
        }
    }

    /// The pictures and the subtitles, which are small and come at once.
    private func saveSides(_ film: SavedFilm, model: AppModel, session: JellyfinSession) async {
        var files: [(URL, String)] = film.source.externalSubtitles.filter(\.isTextSubtitle).map {
            (JellyfinURLs.externalSubtitle(session: session, itemId: film.id, mediaSourceId: film.source.id, stream: $0), SavedFilm.subtitleName($0))
        }
        if let url = model.backdropURL(film.movie) { files.append((url, "wide.jpg")) }
        if let url = model.posterURL(film.movie) { files.append((url, "poster.jpg")) }
        for (url, name) in files {
            guard let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            guard self.film(film.id) != nil else { return }   // removed meanwhile
            try? data.write(to: folder(film.id).appending(path: name))
        }
    }

    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        onBridge.remove(id)
        halfway[id] = nil
        progress[id] = nil
        problems[id] = nil
        films.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: folder(id))
    }

    private func save(_ film: SavedFilm) {
        try? JSONEncoder().encode(film).write(to: folder(film.id).appending(path: "film.json"), options: .atomic)
    }

    private func update(_ id: String, _ change: (inout SavedFilm) -> Void) {
        guard let i = films.firstIndex(where: { $0.id == id }) else { return }
        change(&films[i])
        save(films[i])
    }

    /// The bridge is open again: films stopped halfway go on from where they were.
    func goOn(away: Bool) {
        guard away else { return }
        for (id, data) in halfway where tasks[id] == nil {
            halfway[id] = nil
            let task = bridgeSession.downloadTask(withResumeData: data)
            task.taskDescription = id
            tasks[id] = task
            onBridge.insert(id)
            problems[id] = nil
            progress[id] = progress[id] ?? 0
            task.resume()
        }
    }

    // MARK: - From the delegate

    fileprivate func received(_ id: String, bytes: Int64, of total: Int64) {
        guard let film = film(id), !film.finished else { return }
        let whole = total > 0 ? total : film.bytes
        guard whole > 0 else { return }
        // A conversion has no exact size: never say it is over before it is.
        progress[id] = min(total > 0 ? 1 : 0.99, Double(bytes) / Double(whole))
    }

    fileprivate func arrived(_ id: String, bytes: Int64) {
        update(id) { $0.finished = true; $0.bytes = bytes }
        progress[id] = nil
        tasks[id] = nil
        onBridge.remove(id)
    }

    fileprivate func failed(_ id: String, _ message: String, resume: Data? = nil) {
        guard film(id) != nil else { return }
        tasks[id] = nil
        if onBridge.remove(id) != nil {
            halfway[id] = resume
            problems[id] = resume == nil
                ? "Il download si è interrotto. Fuori casa tieni Sala aperta finché non finisce."
                : "In pausa. Riprende con Sala aperta e casa raggiungibile."
            progress[id] = nil
            return
        }
        progress[id] = nil
        problems[id] = message
    }

    // MARK: - Watching

    func picture(_ id: String, wide: Bool) -> UIImage? {
        guard film(id) != nil else { return nil }
        let names = wide ? ["wide.jpg", "poster.jpg"] : ["poster.jpg"]
        return names.lazy.compactMap { UIImage(contentsOfFile: self.folder(id).appending(path: $0).path) }.first
    }

    func file(_ film: SavedFilm) -> URL { folder(film.id).appending(path: film.fileName) }

    func watched(_ id: String, to seconds: Double) {
        guard film(id) != nil, seconds.isFinite else { return }
        update(id) { $0.position = seconds; $0.watchedAt = Date(); $0.needsSync = true }
    }

    /// Tells Jellyfin how far the films were watched here, or learns it from Jellyfin if they went on elsewhere.
    func sync(_ model: AppModel) async {
        guard let client = model.client, let session = model.session, !Demo.isOn else { return }
        for film in ready {
            guard let online = try? await client.movie(userId: session.userId, id: film.id) else { continue }
            if film.serverIsNewer(online.userData) {
                update(film.id) { $0.position = online.resumeSeconds; $0.needsSync = false }
            } else if film.needsSync {
                do {
                    try await client.reportStopped(itemId: film.id, mediaSourceId: film.source.id, playSessionId: UUID().uuidString, seconds: film.position)
                    update(film.id) { if $0.position == film.position { $0.needsSync = false } }
                } catch {}
            }
        }
    }
}

/// Lives outside the main actor: iOS hands over the finished file and wants it moved before the call returns.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let root: URL
    private let lock = NSLock()
    private var lastTold: [String: Date] = [:]

    init(root: URL) { self.root = root }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        let now = Date()
        let tell = lock.withLock {
            guard now.timeIntervalSince(lastTold[id] ?? .distantPast) > 0.5 else { return false }
            lastTold[id] = now
            return true
        }
        if tell { Task { @MainActor in Downloads.shared.received(id, bytes: totalBytesWritten, of: totalBytesExpectedToWrite) } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let folder = root.appending(path: id, directoryHint: .isDirectory)
        guard (200..<300).contains(code) else {
            Task { @MainActor in Downloads.shared.failed(id, "Jellyfin non ha dato il film (errore \(code)).") }
            return
        }
        guard let data = try? Data(contentsOf: folder.appending(path: "film.json")),
              let film = try? JSONDecoder().decode(SavedFilm.self, from: data) else { return }   // removed meanwhile
        do {
            let place = folder.appending(path: film.fileName)
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.moveItem(at: location, to: place)
            let bytes = Int64((try? place.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            Task { @MainActor in Downloads.shared.arrived(id, bytes: bytes) }
        } catch {
            Task { @MainActor in Downloads.shared.failed(id, "Non riesco a salvare il film su questo dispositivo.") }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription, (error as? URLError)?.code != .cancelled else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in Downloads.shared.failed(id, "Il download si è interrotto.", resume: resume) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            Downloads.shared.wakeDone?()
            Downloads.shared.wakeDone = nil
        }
    }
}

// MARK: - On a film's page

/// "Scarica", then how far it is, then "Scaricato": one button for the whole life of a download.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let movie: Movie
    @State private var choosing = false
    @State private var removing = false

    var body: some View {
        let downloads = Downloads.shared
        Group {
            if let part = downloads.progress[movie.id] {
                Button { removing = true } label: {
                    HStack(spacing: 10) {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                            .overlay { Circle().trim(from: 0, to: part).stroke(.tint, style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)) }
                            .frame(width: 20, height: 20)
                        Text(part, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                }
                .accessibilityLabel("In download")
            } else if let film = downloads.film(movie.id), film.finished {
                Button { removing = true } label: { Label("Scaricato", systemImage: "checkmark.circle.fill") }
            } else {
                Button { choosing = true } label: { Label("Scarica", systemImage: "arrow.down.to.line") }
            }
        }
        .buttonStyle(.alt)
        .confirmationDialog("Scarica \(movie.title)", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(movie.mediaSources?.first?.offeredQualities(seconds: movie.durationSeconds) ?? StreamQuality.allCases, id: \.self) { quality in
                Button(label(quality)) { Task { await downloads.start(movie, quality: quality, model: model) } }
            }
        } message: {
            Text("Originale è il file così com'è. Le altre le prepara Jellyfin mentre scarichi: occupano meno, ma il NAS lavora e tengono una sola lingua." + (model.link.isAway ? "\n\nSei fuori casa: il download va avanti solo con Sala aperta." : ""))
        }
        .confirmationDialog(downloads.progress[movie.id] == nil ? "Film scaricato" : "Download in corso", isPresented: $removing, titleVisibility: .visible) {
            Button(downloads.progress[movie.id] == nil ? "Elimina da questo dispositivo" : "Interrompi il download", role: .destructive) {
                downloads.remove(movie.id)
            }
        } message: {
            if let film = downloads.film(movie.id), film.finished {
                Text("Occupa \(Downloads.NoRoom.text(film.bytes)). Nella libreria di Jellyfin resta.")
            }
        }
    }

    private func label(_ quality: StreamQuality) -> String {
        guard let bytes = movie.mediaSources?.first?.expectedBytes(quality: quality, seconds: movie.durationSeconds), bytes > 0 else { return quality.label }
        return "\(quality.label), \(quality.isConverted ? "circa " : "")\(Downloads.NoRoom.text(bytes))"
    }
}

// MARK: - In Impostazioni

struct DownloadsView: View {
    var body: some View {
        @Bindable var downloads = Downloads.shared
        List {
            if !downloads.films.isEmpty {
                Section {
                    ForEach(downloads.films) { film in
                        HStack(spacing: 14) {
                            PosterImage(url: nil, title: film.movie.title, local: downloads.picture(film.id, wide: false)).frame(width: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(film.movie.title)
                                Text(state(film)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Elimina", role: .destructive) { downloads.remove(film.id) } }
                        .contextMenu { Button("Elimina", systemImage: "trash", role: .destructive) { downloads.remove(film.id) } }
                    }
                } footer: {
                    Text("Occupano \(Downloads.NoRoom.text(downloads.usedBytes)). \(Self.howToDelete)")
                }
            }
            #if os(iOS)
            Section {
                Toggle("Scarica anche con i dati mobili", isOn: $downloads.onCellular)
            } footer: {
                Text("Un film può pesare molti gigabyte. Vale per i prossimi download.")
            }
            #endif
        }
        .overlay {
            if downloads.films.isEmpty {
                ContentUnavailableView("Nessun film scaricato", systemImage: "arrow.down.to.line",
                                       description: Text("Apri un film e tocca Scarica: lo guardi anche senza rete."))
            }
        }
        .navigationTitle("Film scaricati")
    }

    #if os(macOS)
    private static let howToDelete = "Fai clic destro su un film per eliminarlo."
    #else
    private static let howToDelete = "Scorri un film verso sinistra per eliminarlo."
    #endif

    private func state(_ film: SavedFilm) -> String {
        if let problem = Downloads.shared.problems[film.id] { return problem }
        if let part = Downloads.shared.progress[film.id] { return "In download, \(part.formatted(.percent.precision(.fractionLength(0))))" }
        return "\(film.quality.label), \(Downloads.NoRoom.text(film.bytes))"
    }
}
