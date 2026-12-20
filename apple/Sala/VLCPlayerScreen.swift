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

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastTimeMs: Int32 = -1
    @ObservationIgnored private var stalledTicks = 0
    @ObservationIgnored private let reporter: PlaybackReporter
    @ObservationIgnored private let fallbackLength: Double

    init(request: PlaybackRequest, reporter: PlaybackReporter) {
        self.reporter = reporter
        self.fallbackLength = request.movie.durationSeconds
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
        reporter.start(seconds: time)
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        reporter.stop(seconds: time)
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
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
        audioTracks = Self.tracks(names: player.audioTrackNames, ids: player.audioTrackIndexes)
        subtitleTracks = Self.tracks(names: player.videoSubTitlesNames, ids: player.videoSubTitlesIndexes)
        currentAudio = player.currentAudioTrackIndex
        currentSubtitle = player.currentVideoSubTitleIndex
        if Date().timeIntervalSince(lastReport) > 10 {
            lastReport = Date()
            reporter.progress(seconds: time, paused: !isPlaying)
        }
    }

    private static func tracks(names: [Any]?, ids: [Any]?) -> [Track] {
        let names = names ?? [], ids = ids ?? []
        return zip(ids, names).compactMap { id, name in
            guard let number = id as? NSNumber else { return nil }
            return Track(id: number.int32Value, name: (name as? String) ?? "Traccia \(number)")
        }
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

            // A clear layer above the picture catches the taps that show and hide the controls.
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }

            if controller.isBuffering && !controller.failed {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
            }
            if controller.failed {
                ContentUnavailableView("Non riesco ad aprire il file", systemImage: "exclamationmark.triangle",
                                       description: Text("Controlla che il server sia raggiungibile e riprova."))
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
                HStack(spacing: 18) {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Chiudi")
                    Text(request.movie.title).font(.headline).lineLimit(1)
                    Spacer()
                    trackMenu
                }
                Spacer()
                HStack(spacing: 56) {
                    Button { controller.skip(-10); scheduleHide() } label: {
                        Image(systemName: "gobackward.10").font(.system(size: 34))
                    }
                    .accessibilityLabel("Indietro di 10 secondi")
                    Button { controller.togglePlay(); scheduleHide() } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 54))
                            .frame(width: 80, height: 80)
                    }
                    .accessibilityLabel(controller.isPlaying ? "Pausa" : "Riproduci")
                    Button { controller.skip(30); scheduleHide() } label: {
                        Image(systemName: "goforward.30").font(.system(size: 34))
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
            Section("Audio") {
                ForEach(controller.audioTracks.filter { $0.id >= 0 }) { track in
                    Button { controller.selectAudio(track.id) } label: {
                        if track.id == controller.currentAudio { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                    }
                }
            }
            Section("Sottotitoli") {
                Button { controller.selectSubtitle(-1) } label: {
                    if controller.currentSubtitle < 0 { Label("Nessuno", systemImage: "checkmark") } else { Text("Nessuno") }
                }
                ForEach(controller.subtitleTracks.filter { $0.id >= 0 }) { track in
                    Button { controller.selectSubtitle(track.id) } label: {
                        if track.id == controller.currentSubtitle { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Audio e sottotitoli")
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
        controller.close()
        dismiss()
    }
}
