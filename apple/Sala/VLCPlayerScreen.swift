import Observation
import SalaKit
import SwiftUI
import UIKit
import VLCKitSPM

struct Track: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Wraps VLCMediaPlayer and reads its state twice a second: simpler and sturdier than the delegate.
@MainActor
@Observable
final class VLCController {
    let player = VLCMediaPlayer()
    var isPlaying = false
    var isBuffering = true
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

    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastTimeMs: Int32 = -1
    @ObservationIgnored private var stalledTicks = 0
    @ObservationIgnored private let reporter: PlaybackReporter
    @ObservationIgnored private let fallbackLength: Double
    @ObservationIgnored private let externalSubtitles: [URL]
    @ObservationIgnored private let audioNames: [String]
    @ObservationIgnored private let subtitleNames: [String]
    @ObservationIgnored private var viewSize: CGSize = .zero

    init(request: PlaybackRequest, reporter: PlaybackReporter) {
        self.reporter = reporter
        self.fallbackLength = request.movie.durationSeconds
        self.externalSubtitles = request.externalSubtitles
        // Jellyfin's names ("Italiano - AC3 5.1") are clearer than the file's ("Track 1"):
        // VLC lists audio in file order, then the subtitles inside the file, then the ones loaded from outside.
        self.audioNames = request.source.audio.sorted { $0.index < $1.index }.map(Self.name)
        self.subtitleNames = (request.source.embeddedSubtitles + request.source.externalSubtitles).map(Self.name)
        let media = VLCMedia(url: request.url)
        media.addOption(":network-caching=3000")
        if request.startSeconds > 0 {
            media.addOption(":start-time=\(Int(request.startSeconds))")
        }
        player.media = media
        time = request.startSeconds
        length = request.movie.durationSeconds
    }

    func attach(to view: UIView) {
        player.drawable = view
    }

    func start() {
        player.play()
        for url in externalSubtitles {
            player.addPlaybackSlave(url, type: .subtitle, enforce: false)
        }
        reporter.start(seconds: time)
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Stops off the main thread: VLC's stop can take seconds on a network file, and the screen must close at once.
    func close() {
        timer?.invalidate()
        timer = nil
        reporter.stop(seconds: time)
        UIApplication.shared.isIdleTimerDisabled = false
        nonisolated(unsafe) let player = player
        player.pause()
        DispatchQueue.global(qos: .userInitiated).async {
            player.stop()
            player.drawable = nil
        }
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
        guard fillScreen, viewSize.width > 0, viewSize.height > 0 else {
            player.videoCropGeometry = nil
            return
        }
        "\(Int(viewSize.width)):\(Int(viewSize.height))".withCString { geometry in
            player.videoCropGeometry = UnsafeMutablePointer(mutating: geometry)
        }
    }

    func shiftSubtitles(by seconds: Double) {
        subtitleDelay = seconds == 0 ? 0 : subtitleDelay + seconds
        player.currentVideoSubTitleDelay = Int(subtitleDelay * 1_000_000)
    }

    func togglePlay() {
        if player.isPlaying { player.pause() } else { player.play() }
        reporter.progress(seconds: time, paused: player.isPlaying)
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, length > 0 ? length - 1 : seconds))
        player.time = VLCTime(int: Int32(target * 1000))
        time = target
    }

    func skip(_ delta: Double) { seek(to: time + delta) }

    func selectAudio(_ id: Int32) {
        player.currentAudioTrackIndex = id
        currentAudio = id
    }

    func selectSubtitle(_ id: Int32) {
        player.currentVideoSubTitleIndex = id
        currentSubtitle = id
    }

    private func tick() {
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
            if current > 0 { time = Double(current) / 1000 }
        } else if player.isPlaying || state == .opening || state == .buffering {
            stalledTicks += 1
        }
        isBuffering = (lastTimeMs <= 0 && !failed) || stalledTicks >= 2
        if let mediaLength = player.media?.length.intValue, mediaLength > 0 {
            length = Double(mediaLength) / 1000
        } else if length == 0 {
            length = fallbackLength
        }
        audioTracks = Self.tracks(names: player.audioTrackNames, ids: player.audioTrackIndexes, better: audioNames)
        subtitleTracks = Self.tracks(names: player.videoSubTitlesNames, ids: player.videoSubTitlesIndexes, better: subtitleNames)
        currentAudio = player.currentAudioTrackIndex
        currentSubtitle = player.currentVideoSubTitleIndex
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
        guard found.count == better.count else { return found }
        return zip(found, better).map { Track(id: $0.id, name: $1) }
    }

    private static func name(_ stream: MediaStream) -> String {
        if let title = stream.displayTitle, !title.isEmpty { return title }
        if let language = stream.language { return Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? language }
        return stream.codec?.uppercased() ?? "Traccia \(stream.index)"
    }
}

struct VLCVideoView: UIViewRepresentable {
    let controller: VLCController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        // VLC adds its own subviews here: keep touches for the SwiftUI layer above.
        view.isUserInteractionEnabled = false
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct VLCPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    let request: PlaybackRequest
    @State private var controller: VLCController
    @State private var showControls = true
    @State private var scrubbing: Double?
    @State private var hideTask: Task<Void, Never>?

    init(request: PlaybackRequest, client: JellyfinClient) {
        self.request = request
        _controller = State(initialValue: VLCController(request: request, reporter: PlaybackReporter(client: client, request: request)))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VLCVideoView(controller: controller)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.viewResized($0) }

            // A clear layer above the picture catches the taps that show and hide the controls.
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }

            if controller.isBuffering && !controller.failed {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
            }
            if controller.failed {
                ContentUnavailableView {
                    Label("Non riesco ad aprire il file", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Controlla che il server sia raggiungibile e riprova.")
                } actions: {
                    Button("Chiudi", action: close).buttonStyle(.borderedProminent)
                }
            }
            if showControls { controls.transition(.opacity) }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear {
            controller.start()
            scheduleHide()
        }
        .onChange(of: controller.ended) { _, ended in if ended { close() } }
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { toggleControls() }

            VStack {
                HStack(spacing: 14) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.15), in: .circle)
                            .contentShape(.circle)
                    }
                    .accessibilityLabel("Chiudi")
                    Text(request.movie.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button { controller.setFill(!controller.fillScreen); scheduleHide() } label: {
                        Image(systemName: controller.fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel(controller.fillScreen ? "Mostra tutto il video" : "Riempi lo schermo")
                    trackMenu
                    settingsMenu
                }
                Spacer()
                HStack(spacing: 56) {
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
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private var trackMenu: some View {
        Menu {
            Picker("Audio", selection: Binding(get: { controller.currentAudio },
                                               set: { controller.selectAudio($0); scheduleHide() })) {
                ForEach(controller.audioTracks) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            Picker("Sottotitoli", selection: Binding(get: { controller.currentSubtitle },
                                                     set: { controller.selectSubtitle($0); scheduleHide() })) {
                Text("Nessuno").tag(Int32(-1))
                ForEach(controller.subtitleTracks) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            if controller.currentSubtitle >= 0 {
                Section("Sincronia sottotitoli: \(Self.delayText(controller.subtitleDelay))") {
                    Button("Anticipa di 0,5 s", systemImage: "backward") { controller.shiftSubtitles(by: -0.5) }
                    Button("Ritarda di 0,5 s", systemImage: "forward") { controller.shiftSubtitles(by: 0.5) }
                    if controller.subtitleDelay != 0 {
                        Button("Azzera", systemImage: "arrow.counterclockwise") { controller.shiftSubtitles(by: 0) }
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.title3).frame(width: 44, height: 44).contentShape(.rect)
        }
        .simultaneousGesture(TapGesture().onEnded { hideTask?.cancel() })
        .accessibilityLabel("Audio e sottotitoli")
    }

    private var settingsMenu: some View {
        Menu {
            Picker("Velocità", selection: Binding(get: { controller.rate },
                                                  set: { controller.setRate($0); scheduleHide() })) {
                ForEach(VLCController.rates, id: \.self) { Text(Self.rateText($0)).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Immagine", selection: Binding(get: { controller.fillScreen },
                                                  set: { controller.setFill($0); scheduleHide() })) {
                Text("Mostra tutto il video").tag(false)
                Text("Riempi lo schermo").tag(true)
            }
            .pickerStyle(.inline)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
                if controller.rate != 1 {
                    Text(Self.rateText(controller.rate))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 4)
                        .background(Theme.accent, in: .capsule)
                        .foregroundStyle(.black)
                }
            }
            .contentShape(.rect)
        }
        .simultaneousGesture(TapGesture().onEnded { hideTask?.cancel() })
        .accessibilityLabel("Impostazioni di riproduzione")
    }

    private static func rateText(_ rate: Float) -> String {
        (rate == 1 ? "1" : rate.formatted(.number.precision(.fractionLength(0...2)))) + "×"
    }

    private static func delayText(_ seconds: Double) -> String {
        seconds == 0 ? "a posto" : (seconds > 0 ? "+" : "") + seconds.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    private func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, controller.isPlaying, scrubbing == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { showControls = false }
        }
    }

    private func close() {
        hideTask?.cancel()
        dismiss()
        controller.close()
    }
}
