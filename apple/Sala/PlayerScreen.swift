import Observation
import SalaKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import VLCKitSPM

struct Track: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// How big the subtitles are drawn. VLC measures it backwards: a smaller number means bigger text.
enum SubtitleSize: String, CaseIterable {
    case small, normal, large, huge

    var label: String {
        switch self {
        case .small: "Piccoli"
        case .normal: "Normali"
        case .large: "Grandi"
        case .huge: "Enormi"
        }
    }

    var vlcValue: Int {
        switch self {
        case .small: 20
        case .normal: 16
        case .large: 12
        case .huge: 9
        }
    }
}

/// Wraps VLCMediaPlayer and reads its state twice a second: simpler and sturdier than the delegate.
@MainActor
@Observable
final class VLCController {
    /// A new one for every stream: the old one is stopped aside, see `retire`.
    @ObservationIgnored private var player = VLCMediaPlayer()
    /// Where the film is. It stays the same view while it moves between the whole display and the hall's screen;
    /// inside it, every player draws on a canvas of its own.
    let surface = UIView()
    @ObservationIgnored private var canvas = UIView()
    /// True once the film's own picture is there.
    var started = false
    let request: PlaybackRequest
    var isPlaying = false
    var isBuffering = true
    /// It has been waiting for about ten seconds because the film comes in too slowly, see `LoadProgress.isTooSlow`.
    var isSlow = false
    var time: Double = 0
    var length: Double = 0
    var audioTracks: [Track] = []
    var subtitleTracks: [Track] = []
    var currentAudio: Int32 = -1
    var currentSubtitle: Int32 = -1
    var ended = false
    var failed = false
    var rate: Float = 1
    var fillScreen = false
    /// Seconds; positive shows the subtitles later.
    var subtitleDelay: Double = 0
    private(set) var quality: StreamQuality
    var subtitleSize: SubtitleSize {
        didSet { UserDefaults.standard.set(subtitleSize.rawValue, forKey: "subtitleSize") }
    }
    /// The Jellyfin audio track a converted stream carries (it holds only one).
    private(set) var convertedAudio: Int?

    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastTimeMs: Int32 = -1
    @ObservationIgnored private var stalledTicks = 0
    @ObservationIgnored private let reporter: PlaybackReporter
    @ObservationIgnored private var viewSize: CGSize = .zero
    @ObservationIgnored private var subtitleNames: [String] = []
    /// After the stream is reopened, the subtitle to turn back on once VLC lists it again.
    @ObservationIgnored private var subtitleToRestore: String?
    @ObservationIgnored private let audioStreams: [MediaStream]
    @ObservationIgnored private var seeks = SeekQueue()
    @ObservationIgnored private var seekTimer: Timer?
    /// After this nobody may talk to VLC: while it stops, any question would freeze the whole app.
    @ObservationIgnored private var closed = false
    /// The subtitle files, fetched once for the whole viewing.
    @ObservationIgnored private var subtitleFiles: [Int: Task<URL?, Never>] = [:]
    /// Bumped at every stream, so what was meant for the one before is dropped.
    @ObservationIgnored private var opening = 0
    /// Subtitles still on their way from Jellyfin.
    private(set) var subtitlesComing = 0
    /// While it waits: how much has come in since the wait began, and how fast.
    private(set) var loading = LoadProgress()
    @ObservationIgnored private var readBytes = 0

    init(request: PlaybackRequest, reporter: PlaybackReporter) {
        self.request = request
        self.reporter = reporter
        self.quality = request.quality
        self.subtitleSize = SubtitleSize(rawValue: UserDefaults.standard.string(forKey: "subtitleSize") ?? "") ?? .normal
        self.audioStreams = request.source.audio.sorted { $0.index < $1.index }
        let preferred = audioStreams.first { $0.isDefault == true } ?? audioStreams.first
        self.convertedAudio = preferred?.index
        length = request.movie.durationSeconds
        surface.backgroundColor = .black
        // VLC adds its own subviews here: keep touches for the SwiftUI layer above.
        surface.isUserInteractionEnabled = false
        surface.alpha = 0
        open(at: request.startSeconds)
    }

    // MARK: - Opening and closing

    private func open(at seconds: Double) {
        opening += 1
        player = VLCMediaPlayer()
        canvas = UIView(frame: surface.bounds)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.addSubview(canvas)
        player.drawable = canvas
        let url = request.url(quality: quality, audioStreamIndex: quality.isConverted ? convertedAudio : nil,
                              playSessionId: reporter.playSessionId)
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=3000")
        // 64 MB ahead instead of 16: +30 is often already here, and a network that drops for a while is not noticed.
        if !request.isLocal, !quality.isConverted { media.addOption(":prefetch-buffer-size=65536") }
        // Not VLC's TS reader: with subtitles beside the film it runs to the end by itself, see `isTransportStream`.
        if !quality.isConverted, request.source.isTransportStream { media.addOption(":demux=avformat") }
        media.addOption(":freetype-rel-fontsize=\(subtitleSize.vlcValue)")
        if seconds > 0 { media.addOption(":start-time=\(Int(seconds))") }
        player.media = media
        reporter.method = quality.isConverted ? "Transcode" : "DirectPlay"
        // Jellyfin's names ("Italiano - AC3 5.1") are clearer than the file's ("Track 1"). VLC lists the
        // subtitles inside the file first, then the files in the order they are added.
        subtitleNames = quality.isConverted ? [] : MediaStream.names(request.source.embeddedSubtitles)
        seeks.reset()
        time = seconds
        lastTimeMs = -1
        stalledTicks = 0
        isBuffering = true
        isSlow = false
        failed = false
        readBytes = 0
        loading = LoadProgress(target: startBytes)
    }

    /// About what VLC holds before it shows the picture: three seconds of the stream (its network cache), and never less than 2 MB.
    private var startBytes: Double {
        let bitsPerSecond = Double(quality.bitsPerSecond(original: request.source.bitrate) ?? 8_000_000)
        return max(2_000_000, bitsPerSecond / 8 * 3)
    }

    /// VLC reads the subtitle files one by one before it shows the film, and Jellyfin may need long to extract them:
    /// so Sala fetches them by itself while the film starts, and gives them to VLC when they are here.
    private func addSubtitleFiles() {
        let files = request.subtitleFiles(quality: quality), current = opening
        let inside = quality.isConverted ? [] : request.source.embeddedSubtitles
        let names = MediaStream.names(inside + files).suffix(files.count)
        subtitlesComing = files.count
        for (stream, name) in zip(files, names) {
            let file = subtitleFiles[stream.index] ?? Task { [request] in await request.fetchSubtitle(stream) }
            subtitleFiles[stream.index] = file
            Task { [weak self] in
                let url = await file.value
                guard let self, !self.closed, self.opening == current else { return }
                self.subtitlesComing -= 1
                guard let url else {
                    self.subtitleFiles[stream.index] = nil   // the next stream tries again
                    return
                }
                self.subtitleNames.append(name)
                self.player.addPlaybackSlave(url, type: .subtitle, enforce: false)
            }
        }
    }

    func start() {
        if Demo.isOn, Demo.file == nil { return startDemo() }
        player.play()
        addSubtitleFiles()
        reporter.start(seconds: time)
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Screenshots have no film to play: the controls stand over its picture.
    private func startDemo() {
        isBuffering = false
        isPlaying = true
        time = request.startSeconds + 1
        audioTracks = zip(1..., MediaStream.names(audioStreams)).map { Track(id: $0, name: $1) }
        subtitleTracks = zip(1..., subtitleNames).map { Track(id: $0, name: $1) }
        currentAudio = 1
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        seekTimer?.invalidate()
        seekTimer = nil
        subtitleFiles.values.forEach { $0.cancel() }
        reporter.stop(seconds: time)
        if quality.isConverted { reporter.stopConversion() }
        UIApplication.shared.isIdleTimerDisabled = false
        retire()
        request.dropSubtitles()
    }

    /// Lets the current player go. Stopping can take seconds, and forever when the network died during a conversion;
    /// meanwhile every question to that player waits too. So it happens aside, and the player is never touched again.
    private func retire() {
        nonisolated(unsafe) let old = player
        let view = canvas
        old.pause()
        view.isHidden = true
        DispatchQueue.global(qos: .userInitiated).async {
            old.stop()
            // The view must be let go on the main thread.
            DispatchQueue.main.async {
                old.drawable = nil
                view.removeFromSuperview()
            }
        }
    }

    /// Opens the stream again where it was, after a change only a new stream can make.
    private func reopen() {
        guard !closed else { return }
        let at = time
        subtitleToRestore = subtitleTracks.first { $0.id == currentSubtitle }?.name ?? subtitleToRestore
        if reporter.method == "Transcode" { reporter.stopConversion() }
        reporter.newSession()   // another stream, another name: ending the old one must not end the new one
        retire()
        open(at: at)
        player.play()
        addSubtitleFiles()
        if rate != 1 { player.rate = rate }
        applyFill()
        reporter.progress(seconds: at, paused: false)
    }

    // MARK: - Controls

    func togglePlay() {
        guard !closed else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        reporter.progress(seconds: time, paused: player.isPlaying)
    }

    func seek(to seconds: Double) { ask(seconds, final: true) }

    func skip(_ delta: Double) { ask(time + delta, final: false) }

    private func ask(_ seconds: Double, final: Bool) {
        guard !closed else { return }
        let target = max(0, min(seconds, length > 0 ? length - 1 : seconds))
        time = target
        if Demo.isOn { return }
        seeks.ask(target, at: CACurrentMediaTime(), final: final)
        moveSeeks()
        guard seekTimer == nil else { return }
        // Only while a jump is under way: a closer look than `tick`.
        seekTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.moveSeeks() }
        }
    }

    private func moveSeeks() {
        guard !closed else { return }
        let clock = Double(player.time.intValue) / 1000
        if let target = seeks.next(clock: clock, paused: isHeld, now: CACurrentMediaTime()) {
            player.time = VLCTime(int: Int32(target * 1000))
        }
        if seeks.destination == nil {
            seekTimer?.invalidate()
            seekTimer = nil
        }
    }

    func setQuality(_ value: StreamQuality) {
        guard !closed, value != quality else { return }
        if !quality.isConverted, let position = audioTracks.firstIndex(where: { $0.id == currentAudio }),
           position < audioStreams.count {
            convertedAudio = audioStreams[position].index   // keep the language you were listening to
        }
        quality = value
        reopen()
    }

    /// What to try when the connection is too slow for this one.
    var lighterQuality: StreamQuality? {
        request.source.lighterQuality(than: quality, seconds: request.movie.durationSeconds)
    }

    /// The film has started and stands still because someone paused it. `player.state` does not tell: after a jump
    /// in pause VLCKit says "buffering" and never goes back to "paused", so Sala waited for a film nobody was playing.
    private var isHeld: Bool { lastTimeMs > 0 && !player.isPlaying }

    /// The audio choices: VLC's tracks for the original file; Jellyfin's for a converted stream,
    /// which carries one track, so a change asks Jellyfin for a new stream.
    var audioChoices: [Track] {
        guard quality.isConverted else { return audioTracks }
        return zip(audioStreams, MediaStream.names(audioStreams)).map { Track(id: Int32($0.index), name: $1) }
    }

    var selectedAudio: Int32 {
        quality.isConverted ? Int32(convertedAudio ?? -1) : currentAudio
    }

    func chooseAudio(_ id: Int32) {
        if quality.isConverted {
            guard Int(id) != convertedAudio else { return }
            convertedAudio = Int(id)
            reopen()
        } else {
            player.currentAudioTrackIndex = id
            currentAudio = id
        }
    }

    func selectSubtitle(_ id: Int32) {
        player.currentVideoSubTitleIndex = id
        currentSubtitle = id
        subtitleToRestore = nil
    }

    func setSubtitleSize(_ size: SubtitleSize) {
        guard size != subtitleSize else { return }
        subtitleSize = size
        let selector = NSSelectorFromString("setTextRendererFontSize:")
        if player.responds(to: selector) {
            player.perform(selector, with: NSNumber(value: size.vlcValue))
        } else {
            reopen()   // older VLCKit: the size is read when the stream opens
        }
    }

    func shiftSubtitles(by seconds: Double) {
        subtitleDelay = seconds == 0 ? 0 : subtitleDelay + seconds
        player.currentVideoSubTitleDelay = Int(subtitleDelay * 1_000_000)
    }

    func setRate(_ value: Float) {
        player.rate = value
        rate = value
    }

    func setFill(_ on: Bool) {
        fillScreen = on
        applyFill()
    }

    func viewResized(_ size: CGSize) {
        viewSize = size
        if fillScreen { applyFill() }
    }

    /// Fill crops the picture to the screen's shape instead of leaving black bands.
    private func applyFill() {
        guard !closed else { return }
        guard fillScreen, viewSize.width > 0, viewSize.height > 0 else {
            player.videoCropGeometry = nil
            return
        }
        "\(Int(viewSize.width)):\(Int(viewSize.height))".withCString { geometry in
            player.videoCropGeometry = UnsafeMutablePointer(mutating: geometry)
        }
    }

    // MARK: - Reading VLC

    private func tick() {
        guard !closed else { return }
        let state = player.state
        isPlaying = player.isPlaying
        if state == .error { failed = true }
        if state == .ended { ended = true }
        // VLCKit reports "buffering" all the time, even while the picture moves:
        // show the spinner only when the clock has not moved for a second while playing.
        let current = player.time.intValue
        if current != lastTimeMs {
            lastTimeMs = current
            stalledTicks = 0
            if current > 0, seeks.destination == nil { time = Double(current) / 1000 }
        } else if player.isPlaying {
            stalledTicks += 1
        } else {
            stalledTicks = 0
        }
        // A jump shows the spinner at once: the picture stands still until the new point is here.
        let jumping = seeks.destination != nil && !isHeld
        let wasBuffering = isBuffering
        isBuffering = ((lastTimeMs <= 0 || jumping) && !failed) || stalledTicks >= 2
        // Bytes read from the network so far: their growth while it waits is what the spinner tells.
        let read = Int(player.media?.statistics.readBytes ?? 0)
        if isBuffering {
            if !wasBuffering { loading = LoadProgress(target: startBytes) }
            loading.add(bytes: Double(max(0, read - readBytes)), seconds: 0.5)
        }
        readBytes = read
        let slow = isBuffering && loading.isTooSlow
        if isSlow != slow { isSlow = slow }
        if !started, !isBuffering {
            started = true
            UIView.animate(withDuration: 0.4) { self.surface.alpha = 1 }
        }
        if !quality.isConverted, let mediaLength = player.media?.length.intValue, mediaLength > 0 {
            length = Double(mediaLength) / 1000
        } else if length == 0 {
            length = request.movie.durationSeconds
        }
        audioTracks = Self.tracks(names: player.audioTrackNames, ids: player.audioTrackIndexes,
                                  better: quality.isConverted ? [] : MediaStream.names(audioStreams))
        subtitleTracks = Self.tracks(names: player.videoSubTitlesNames, ids: player.videoSubTitlesIndexes, better: subtitleNames)
        currentAudio = player.currentAudioTrackIndex
        currentSubtitle = player.currentVideoSubTitleIndex
        if let wanted = subtitleToRestore, let track = subtitleTracks.first(where: { $0.name == wanted }) {
            selectSubtitle(track.id)
        }
        if Date().timeIntervalSince(lastReport) > 10 {
            lastReport = Date()
            reporter.progress(seconds: time, paused: !isPlaying)
        }
    }

    /// VLC's tracks without "Disable", named after Jellyfin when the two lists line up.
    private static func tracks(names: [Any]?, ids: [Any]?, better: [String]) -> [Track] {
        let names = names ?? [], ids = ids ?? []
        let found: [Track] = zip(ids, names).compactMap { id, name in
            guard let number = id as? NSNumber, number.int32Value >= 0 else { return nil }
            return Track(id: number.int32Value, name: (name as? String) ?? "Traccia \(number)")
        }
        guard !better.isEmpty, found.count == better.count else { return found }
        return zip(found, better).map { Track(id: $0.id, name: $1) }
    }
}

#if os(macOS)
struct VLCVideoView: NSViewRepresentable {
    let controller: VLCController

    func makeNSView(context: Context) -> UIView { controller.surface }
    func updateNSView(_ view: UIView, context: Context) {}
}
#else
struct VLCVideoView: UIViewRepresentable {
    let controller: VLCController

    func makeUIView(context: Context) -> UIView {
        controller.surface
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

/// The panels that open from the bar under the timeline, one per subject, like Prime Video.
enum PlayerPanel: String, Identifiable {
    case audio, subtitles, quality, speed, episodes
    var id: String { rawValue }

    var title: String {
        switch self {
        case .episodes: "Episodi"
        case .audio: "Audio"
        case .subtitles: "Sottotitoli"
        case .quality: "Qualità"
        case .speed: "Velocità"
        }
    }
}

/// The film: on the whole display, or on the screen of the hall with walls and seats around ("In sala", iPad only).
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: PlaybackRequest
    @State private var controller: VLCController
    @State private var showControls = true
    @State private var scrubbing: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var panel: PlayerPanel?
    @State private var hall: Hall?
    @State private var around = false
    @State private var picture: UIImage?
    @State private var showsNotice = true
    @State private var closing = false
    /// Series: the episodes of this season, and the one that plays after this.
    @State private var seasonEpisodes: [Movie] = []
    @State private var nextEpisode: Movie?
    @State private var previousEpisode: Movie?
    /// The episode being opened in place of this one.
    @State private var switching: Movie?
    /// "Episodio successivo" was put away for this episode: the player closes at the end as for a film.
    @State private var nextDismissed = false

    init(request: PlaybackRequest, client: JellyfinClient) {
        self.request = request
        _controller = State(initialValue: VLCController(request: request, reporter: PlaybackReporter(client: client, request: request)))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if AppModel.hasHall {
                    if let hall { HallView(hall: hall, video: controller.surface).accessibilityHidden(true) }
                } else {
                    // Until the first frame arrives, the film's picture keeps its place.
                    Color.black
                        .overlay { if let picture { Image(uiImage: picture).resizable().scaledToFit() } }
                        .overlay { VLCVideoView(controller: controller) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.viewResized($0) }

            // A clear layer above the picture: a tap shows or hides the controls, a pinch fills or fits the screen.
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                #if os(macOS)
                .onTapGesture(count: 2) { PlayerKeys.toggleFullScreen() }
                #endif
                .onTapGesture { backgroundTapped() }
                .gesture(MagnifyGesture().onEnded { value in
                    guard !around else { return }
                    if value.magnification > 1.1 { controller.setFill(true) }
                    if value.magnification < 0.9 { controller.setFill(false) }
                })

            if (controller.isBuffering && !controller.failed) || switching != nil {
                loadingView.allowsHitTesting(false)
            }
            if controller.failed {
                ContentUnavailableView {
                    Label("Non riesco ad aprire il file", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(controller.quality.isConverted
                         ? "Jellyfin non riesce a convertirlo. Prova la qualità Originale."
                         : "Controlla che il server sia raggiungibile e riprova.")
                } actions: {
                    Button("Chiudi", action: close).buttonStyle(.main)
                }
            }
            if showControls, !closing { controls.transition(.opacity) }
            if controller.isSlow, !controller.failed, !request.isLocal, panel == nil, let lighter = controller.lighterQuality {
                VStack(spacing: 12) {
                    Text("Il film arriva troppo piano per questa qualità.")
                    Button("Passa a \(lighter.label)") { controller.setQuality(lighter) }.buttonStyle(.main)
                }
                .padding(20)
                .background(.regularMaterial, in: .rect(cornerRadius: 26))
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, height == .compact ? 110 : 170)
            }
            if let notice = request.notice, showsNotice, !closing {
                Text(notice)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 22))
                    .frame(maxWidth: 460)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, height == .compact ? 64 : 96)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .task {
                        AccessibilityNotification.Announcement(notice).post()
                        guard !Demo.isOn else { return }
                        try? await Task.sleep(for: .seconds(8))
                        withAnimation { showsNotice = false }
                    }
            }
            // iPhone on its side has no room beside the controls: there the card waits for them to hide.
            if let nextEpisode, inCredits, !nextDismissed, !closing, panel == nil, !(showControls && height == .compact) {
                nextCard(nextEpisode).transition(.opacity)
            }
            if let panel {
                panelView(panel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .allowsHitTesting(!closing)
        #if os(macOS)
        .modifier(PlayerKeys(
            playPause: { controller.togglePlay(); wake() },
            skip: { controller.skip($0); wake() },
            escape: {
                if panel != nil { backgroundTapped() } else if PlayerKeys.isFullScreen { PlayerKeys.toggleFullScreen() } else { close() }
            },
            moved: wake))
        #endif
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .tint(.white)
        .onAppear {
            SalaDelegate.turnPhone(watching: true)
            openHall()
            controller.start()
            if Demo.isOn { panel = Demo.value(after: "-SalaDemoPanel").flatMap(PlayerPanel.init) } else { scheduleHide() }
            if Demo.arguments.contains("-SalaDemoNext"), height == .compact { showControls = false }
        }
        .task {
            picture = await model.picture(of: request.movie)
            hall?.show(picture, id: request.movie.id, cut: true)
        }
        .onChange(of: controller.started) { runHall() }
        .onChange(of: phase) { if phase == .background { hall?.isRunning = false } else { runHall() } }
        .onChange(of: controller.ended) { _, ended in
            guard ended else { return }
            if let nextEpisode, !nextDismissed { play(nextEpisode) } else { close() }
        }
        .task { await loadEpisodes() }
        // Screenshots: the iPhone turns after the player opens, so the controls step aside once it is on its side.
        .onChange(of: height) { if Demo.arguments.contains("-SalaDemoNext"), height == .compact { showControls = false } }
    }

    // MARK: - Series

    private func loadEpisodes() async {
        let episode = request.movie
        guard episode.isEpisode, let seriesId = episode.seriesId, let client = model.client, let session = model.session else { return }
        guard let all = try? await client.episodes(userId: session.userId, seriesId: seriesId) else {
            // Offline: only the episodes kept on the device can follow.
            let kept = Downloads.shared.ready.map(\.movieNow).filter { $0.seriesId == seriesId }
                .sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
            seasonEpisodes = kept.filter { $0.parentIndexNumber == episode.parentIndexNumber }
            nextEpisode = JellyfinClient.next(after: episode, in: kept)
            previousEpisode = JellyfinClient.previous(before: episode, in: kept)
            return
        }
        seasonEpisodes = all.filter { $0.parentIndexNumber == episode.parentIndexNumber }
        nextEpisode = JellyfinClient.next(after: episode, in: all)
        previousEpisode = JellyfinClient.previous(before: episode, in: all)
    }

    /// The spinner, and below it what has arrived and about how long is left.
    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large).tint(.white)
            if let switching {
                Text([switching.episodeCode, switching.name].compactMap { $0 }.joined(separator: " · "))
                    .font(.headline)
            } else if !request.isLocal, let line = controller.loading.line {
                VStack(spacing: 4) {
                    Text(line).font(.subheadline.weight(.medium)).monospacedDigit()
                    if let detail = controller.loading.detail {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .contentTransition(.numericText())
                .animation(.default, value: line)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    /// The credits are rolling: the last 40 seconds, or the last 3% of a long episode.
    private var inCredits: Bool {
        guard controller.length > 120, controller.started else { return Demo.arguments.contains("-SalaDemoNext") }
        let left = controller.length - controller.time
        return left > 0 && left < max(40, controller.length * 0.03)
    }

    /// Netflix, Disney+ and Prime show the next episode over the credits with a countdown: so does Sala.
    private func nextCard(_ episode: Movie) -> some View {
        let left = max(0, Int((controller.length - controller.time).rounded(.up)))
        let countdown = min(10, left)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Episodio successivo").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text([episode.episodeCode, episode.name].compactMap { $0 }.joined(separator: " · "))
                .font(.headline)
                .lineLimit(2)
            HStack(spacing: 10) {
                Button { play(episode) } label: {
                    Label(controller.started && left <= 10 ? "Guarda fra \(countdown) s" : "Guarda ora", systemImage: "play.fill")
                }
                .buttonStyle(.main)
                Button("Titoli di coda") { withAnimation(.easeOut(duration: 0.2)) { nextDismissed = true } }
                    .buttonStyle(.alt)
            }
        }
        .padding(18)
        .frame(maxWidth: 380, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 26))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 28)
        .padding(.bottom, height == .compact ? 28 : 150)
        .onChange(of: left) { _, now in if now <= 0, controller.started, !nextDismissed { play(episode) } }
    }

    @ViewBuilder private var episodesPanel: some View {
        ForEach(seasonEpisodes) { episode in
            row([episode.episodeCode, episode.name].compactMap { $0 }.joined(separator: " · "),
                detail: episode.isWatched ? "Visto" : (episode.canResume ? Format.remaining(episode) : nil),
                selected: episode.id == request.movie.id) {
                if episode.id != request.movie.id { play(episode) }
            }
        }
        if seasonEpisodes.isEmpty { note("Gli episodi della stagione compaiono appena Jellyfin risponde.") }
    }

    /// Goes straight to another episode, without walking back to the hall in between.
    /// The player stays on screen: a new PlayerScreen takes this one's place (see MainView, `.id`), with fresh state.
    private func play(_ episode: Movie) {
        guard !closing else { return }
        hideTask?.cancel()
        closing = true
        withAnimation(.easeOut(duration: 0.2)) { panel = nil; switching = episode }
        controller.surface.alpha = 0
        controller.close()
        Task {
            if let next = try? await model.playback(of: episode, fromStart: false) {
                model.present(next, animated: false)
                model.playerClosed()
            } else {
                model.leftFrom = around ? .theatre : .full
                model.present(nil, animated: hall == nil)
                model.playerClosed()
            }
        }
    }

    // MARK: - The hall around the film

    private func openHall() {
        guard hall == nil, AppModel.hasHall, let new = Hall() else { return }
        new.still = reduceMotion
        new.follows = model.hallFollows
        new.go(.full, cut: true)
        hall = new
        around = model.aroundHall || Demo.arguments.contains("-SalaDemoAround")
        if around { new.go(.theatre, pace: 2.7) }
        runHall()
    }

    private func setAround(_ on: Bool) {
        if on { controller.setFill(false) }
        withAnimation(.easeOut(duration: 0.2)) { around = on }
        hall?.go(on ? .theatre : .full, pace: 3)
        runHall()
        scheduleHide()
    }

    /// With the film on the whole display nobody sees the hall: it stops, and the iPad works only for the film.
    private func runHall() {
        guard let hall, !closing else { return }
        hall.isRunning = true
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !around, controller.started, !closing { hall.isRunning = false }
        }
    }

    // MARK: - Controls

    private func episodeButton(_ episode: Movie?, _ symbol: String, _ label: String) -> some View {
        Button { if let episode { play(episode) } } label: {
            Image(systemName: symbol).font(.system(size: 26)).frame(width: 52, height: 64).contentShape(.rect)
        }
        .disabled(episode == nil)
        .opacity(episode == nil ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityValue(episode.map { [$0.episodeCode, $0.name].compactMap { $0 }.joined(separator: ", ") } ?? "")
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack {
                HStack(spacing: 14) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .accessibilityLabel("Chiudi")
                    Text(request.movie.fullTitle).font(.headline).lineLimit(1)
                    Spacer()
                    if hall != nil {
                        Button { setAround(!around) } label: {
                            Label(around ? "A tutto schermo" : "In sala", systemImage: around ? "arrow.up.left.and.arrow.down.right" : "chair.lounge")
                        }
                        .buttonStyle(.alt)
                    }
                }
                Spacer()
                HStack(spacing: request.movie.isEpisode ? 36 : 56) {
                    if request.movie.isEpisode {
                        episodeButton(previousEpisode, "backward.end.fill", "Episodio precedente")
                    }
                    Button { controller.skip(-10); scheduleHide() } label: {
                        Image(systemName: "gobackward.10").font(.system(size: 34)).frame(width: 64, height: 64).contentShape(.rect)
                    }
                    .accessibilityLabel("Indietro di 10 secondi")
                    Button { controller.togglePlay(); scheduleHide() } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 54))
                            .frame(width: 80, height: 80)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel(controller.isPlaying ? "Pausa" : "Riproduci")
                    Button { controller.skip(30); scheduleHide() } label: {
                        Image(systemName: "goforward.30").font(.system(size: 34)).frame(width: 64, height: 64).contentShape(.rect)
                    }
                    .accessibilityLabel("Avanti di 30 secondi")
                    if request.movie.isEpisode {
                        episodeButton(nextEpisode, "forward.end.fill", "Episodio successivo")
                    }
                }
                Spacer()
                VStack(spacing: 6) {
                    Slider(value: Binding(get: { scrubbing ?? controller.time },
                                          set: { scrubbing = $0 }),
                           in: 0...max(controller.length, 1)) { editing in
                        if !editing, let value = scrubbing {
                            controller.seek(to: value)
                            scrubbing = nil
                            scheduleHide()
                        } else {
                            hideTask?.cancel()
                        }
                    }
                    HStack {
                        Text(Format.clock(scrubbing ?? controller.time))
                        Spacer()
                        Text("-" + Format.clock(max(0, controller.length - (scrubbing ?? controller.time))))
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                }
                bottomBar.padding(.top, 6)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        // On a narrow display the names go and the icons stay.
        ViewThatFits(in: .horizontal) {
            barButtons
            barButtons.labelStyle(.iconOnly)
        }
    }

    private var barButtons: some View {
        HStack(spacing: 8) {
            barButton(.audio, "Audio", "speaker.wave.2")
            barButton(.subtitles, "Sottotitoli", controller.currentSubtitle >= 0 ? "captions.bubble.fill" : "captions.bubble")
            if !request.isLocal { barButton(.quality, controller.quality == .original ? "Qualità" : controller.quality.label, "dial.medium") }
            barButton(.speed, controller.rate == 1 ? "Velocità" : Self.rateText(controller.rate), "gauge.with.dots.needle.67percent")
            if request.movie.isEpisode { barButton(.episodes, "Episodi", "rectangle.stack") }
            Spacer(minLength: 0)
            if !around {
                Button { controller.setFill(!controller.fillScreen); scheduleHide() } label: {
                    Label(controller.fillScreen ? "Mostra tutto" : "Riempi",
                          systemImage: controller.fillScreen ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .contentShape(.rect)
                }
            }
        }
    }

    private func barButton(_ target: PlayerPanel, _ title: String, _ icon: String) -> some View {
        Button { open(target) } label: {
            Label(title, systemImage: icon)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(panel == target ? Color.white.opacity(0.2) : Color.clear, in: .capsule)
                .contentShape(.capsule)
        }
        .accessibilityLabel(target.title)
    }

    // MARK: - Panels

    private func panelView(_ which: PlayerPanel) -> some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(which.title).font(.title3.bold())
                    Spacer()
                    Button { withAnimation(.easeOut(duration: 0.2)) { panel = nil }; scheduleHide() } label: {
                        Image(systemName: "xmark").font(.headline).frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: .circle).contentShape(.circle)
                    }
                    .accessibilityLabel("Chiudi il pannello")
                }
                .padding(.bottom, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        switch which {
                        case .audio: audioPanel
                        case .subtitles: subtitlesPanel
                        case .quality: qualityPanel
                        case .speed: speedPanel
                        case .episodes: episodesPanel
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(20)
            .frame(maxWidth: 360)
            .frame(maxHeight: height == .compact ? 320 : 560)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: .rect(cornerRadius: 26))
            .padding(.trailing, 24)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    @ViewBuilder private var audioPanel: some View {
        let choices = controller.audioChoices
        if choices.isEmpty {
            note("Le tracce audio compaiono appena il film parte.")
        }
        ForEach(choices) { track in
            row(track.name, selected: track.id == controller.selectedAudio) { controller.chooseAudio(track.id) }
        }
        if controller.quality.isConverted {
            note("Con la qualità \(controller.quality.label) cambiare lingua fa ripartire il film da dov'eri.")
        }
    }

    @ViewBuilder private var subtitlesPanel: some View {
        row("Nessuno", selected: controller.currentSubtitle < 0) { controller.selectSubtitle(-1) }
        ForEach(controller.subtitleTracks) { track in
            row(track.name, selected: track.id == controller.currentSubtitle) { controller.selectSubtitle(track.id) }
        }
        if controller.subtitleTracks.isEmpty {
            note(request.source.subtitles.isEmpty
                 ? "Jellyfin non ha sottotitoli per questo film."
                 : "I sottotitoli compaiono appena il film parte.")
        } else if controller.subtitlesComing > 0 {
            note("Altri sottotitoli stanno arrivando da Jellyfin.")
        }
        if controller.quality.isConverted, request.source.subtitles.contains(where: \.isGraphicSubtitle) {
            note("I sottotitoli in immagini (Blu-ray) si vedono solo con la qualità Originale.")
        }
        section("Grandezza")
        Picker("Grandezza", selection: Binding(get: { controller.subtitleSize }, set: { controller.setSubtitleSize($0) })) {
            ForEach(SubtitleSize.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        section("Sincronia")
        Stepper {
            Text(Self.delayText(controller.subtitleDelay)).monospacedDigit()
        } onIncrement: {
            controller.shiftSubtitles(by: 0.5)
        } onDecrement: {
            controller.shiftSubtitles(by: -0.5)
        }
        .padding(.horizontal, 10)
        if controller.subtitleDelay != 0 {
            Button("Azzera") { controller.shiftSubtitles(by: 0) }.foregroundStyle(.tint).padding(.horizontal, 10).frame(minHeight: 36)
        }
        note("Se i sottotitoli arrivano prima delle voci premi +, se arrivano dopo premi −.")
    }

    @ViewBuilder private var qualityPanel: some View {
        let offered = request.source.offeredQualities(seconds: request.movie.durationSeconds)
        ForEach(StreamQuality.allCases.filter { offered.contains($0) || $0 == controller.quality }, id: \.self) { quality in
            row(quality.label, detail: quality.detail, selected: quality == controller.quality) {
                controller.setQuality(quality)
                // Away from home it is a choice for this film: at home the usual one comes back.
                if !request.isAway { model.quality = quality }
            }
        }
        if request.isAway { note("Sei fuori casa: questa scelta vale solo per questo film.") }
        if offered.count < StreamQuality.allCases.count { note("Questo film è già leggero: vedi solo le qualità che pesano meno dell'originale.") }
        note("Originale è la migliore, ma serve una connessione veloce. Le altre fanno convertire il film a Jellyfin mentre lo guardi: utili fuori casa o se si blocca.")
    }

    @ViewBuilder private var speedPanel: some View {
        ForEach(VLCController.rates, id: \.self) { rate in
            row(rate == 1 ? "Normale" : Self.rateText(rate), selected: rate == controller.rate) { controller.setRate(rate) }
        }
    }

    private func row(_ title: String, detail: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.tint)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(selected ? .semibold : .regular))
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(selected ? Color.white.opacity(0.08) : Color.clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Behaviour

    private static func rateText(_ rate: Float) -> String {
        (rate == 1 ? "1" : rate.formatted(.number.precision(.fractionLength(0...2)))) + "×"
    }

    private static func delayText(_ seconds: Double) -> String {
        seconds == 0 ? "A tempo" : (seconds > 0 ? "+" : "") + seconds.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    private func open(_ target: PlayerPanel) {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { panel = panel == target ? nil : target }
    }

    private func backgroundTapped() {
        if panel != nil {
            withAnimation(.easeOut(duration: 0.2)) { panel = nil }
            scheduleHide()
        } else {
            toggleControls()
        }
    }

    private func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    #if os(macOS)
    /// The mouse moved or a key was pressed: the controls come back for a while.
    private func wake() {
        if !showControls { withAnimation(.easeOut(duration: 0.2)) { showControls = true } }
        scheduleHide()
    }
    #endif

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, controller.isPlaying, scrubbing == nil, panel == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { showControls = false }
            #if os(macOS)
            NSCursor.setHiddenUntilMouseMoves(true)
            #endif
        }
    }

    private func close() {
        guard !closing else { return }
        hideTask?.cancel()
        closing = true
        controller.surface.alpha = 0
        controller.close()
        SalaDelegate.turnPhone(watching: false)
        model.leftFrom = around ? .theatre : .full
        model.present(nil, animated: hall == nil)
        model.playerClosed()
    }
}
