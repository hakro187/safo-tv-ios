import SwiftUI
import AVFoundation
import MobileVLCKit

// MARK: - VLC engine
// AVPlayer cannot decode many IPTV live streams (audio-only) nor MKV/AC3/DTS
// movies. MobileVLCKit (libVLC) plays live MPEG-TS and virtually all VOD
// containers/codecs, same as the Android build's ExoPlayer route.

final class VLCController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let player = VLCMediaPlayer()
    @Published var playing = false
    @Published var buffering = true
    @Published var current: Double = 0      // seconds
    @Published var duration: Double = 0     // seconds, 0 for live/unknown
    @Published var failed = false
    private var fallbackURL: URL?
    private var triedFallback = false
    private var primaryURL: URL?
    private var isStopping = false
    // Buffering-spinner truth source: actual time advancement. VLCKit keeps
    // reporting .buffering (and may never re-report .playing) while frames
    // are already on screen, so state alone leaves the spinner stuck.
    private var lastTimeMs: Double = -1
    private var lastAdvanceAt = Date.distantPast
    private var stallTimer: Timer?

    override init() {
        super.init()
        player.delegate = self
    }

    func start(url: URL, fallback: URL?) {
        isStopping = false
        primaryURL = url
        fallbackURL = fallback
        triedFallback = false
        load(url)
    }

    private func load(_ url: URL) {
        failed = false
        buffering = true
        lastTimeMs = -1
        lastAdvanceAt = Date()
        startStallTimer()
        let media = VLCMedia(url: url)
        media.addOptions([
            "http-user-agent": "IPTVSmartersPlayer",
            "network-caching": 2000
        ])
        player.media = media
        player.rate = 1
        player.play()
    }

    func retry() {
        if let primaryURL { triedFallback = false; load(primaryURL) }
    }

    func togglePlay() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        let t = min(max(0, seconds), duration)
        player.time = VLCTime(int: Int32(t * 1000))
        current = t
    }

    func seekBy(_ delta: Double) {
        let now = Double(player.time.intValue) / 1000
        if duration > 0 {
            seek(to: now + delta)
        } else if delta < 0 {
            // Live: allow jumping back within the buffer.
            player.time = VLCTime(int: Int32(max(0, now + delta) * 1000))
        }
    }

    func setRate(_ rate: Float) { player.rate = rate }

    func stop() {
        // Prevent the .stopped delegate callback from triggering the
        // live fallback and restarting playback after dismissal.
        isStopping = true
        fallbackURL = nil
        stallTimer?.invalidate()
        stallTimer = nil
        player.stop()
        player.drawable = nil
    }

    // VLCMediaPlayerDelegate
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopping else { return }
            switch self.player.state {
            case .playing:
                self.playing = true
                self.buffering = false
            case .paused:
                self.playing = false
                self.buffering = false
            case .opening, .buffering:
                // Only show the spinner if playback time is not advancing;
                // VLCKit reports .buffering during normal playback too.
                if Date().timeIntervalSince(self.lastAdvanceAt) > 1.5 {
                    self.buffering = true
                }
            case .error, .stopped, .ended:
                self.playing = false
                self.buffering = false
                if self.player.state == .error || (self.current == 0 && self.player.state != .ended) {
                    if !self.triedFallback, let fb = self.fallbackURL {
                        self.triedFallback = true
                        self.load(fb)
                    } else if self.player.state == .error {
                        self.failed = true
                    }
                }
            default:
                break
            }
            self.refreshTimes()
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshTimes() }
    }

    private func refreshTimes() {
        let ms = Double(player.time.intValue)
        if ms >= 0 { current = ms / 1000 }
        if let len = player.media?.length.intValue, len > 0 {
            duration = Double(len) / 1000
        }
        playing = player.isPlaying
        if ms > lastTimeMs + 100 || ms < lastTimeMs - 1000 {
            // Advanced, or seeked backwards: either way playback is alive.
            lastTimeMs = ms
            lastAdvanceAt = Date()
            if buffering { buffering = false }
        }
    }

    /// Shows the spinner only on a genuine stall (time frozen >2.5s while
    /// supposedly playing); hides it as soon as time advances again.
    private func startStallTimer() {
        stallTimer?.invalidate()
        stallTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, !self.isStopping, !self.failed else { return }
            if !self.player.isPlaying {
                // Intentional pause never shows a spinner; initial opening
                // (state .opening/.buffering, not yet playing) still does.
                if self.player.state == .paused && self.buffering {
                    self.buffering = false
                }
                return
            }
            let stalled = Date().timeIntervalSince(self.lastAdvanceAt) > 2.5
            if stalled != self.buffering { self.buffering = stalled }
        }
    }
}

// MARK: - Video surface with aspect modes

final class VideoContainerView: UIView {
    var videoView = UIView()
    weak var player: VLCMediaPlayer?
    var aspectMode = 0 { didSet { setNeedsLayout() } } // 0 fit, 1 fill, 2 stretch
    private var appliedRatio: String?
    private var lastBoundsSize: CGSize = .zero
    private var drawableResetWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        videoView.backgroundColor = .black
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(videoView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }
        switch aspectMode {
        case 1: // fill: inner view has the video's aspect and covers bounds
            let vs = player?.videoSize ?? .zero
            if vs.width > 0, vs.height > 0 {
                let scale = max(b.width / vs.width, b.height / vs.height)
                let w = vs.width * scale, h = vs.height * scale
                videoView.frame = CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2,
                                         width: w, height: h)
            } else {
                videoView.frame = b
            }
            applyRatio(nil)
        case 2: // stretch: force video aspect to the screen's
            videoView.frame = b
            applyRatio("\(Int(b.width)):\(Int(b.height))")
        default: // fit
            videoView.frame = b
            applyRatio(nil)
        }
        // libVLC's vout keeps the drawable size from creation; on rotation
        // the picture freezes (audio continues) unless the drawable is
        // re-attached at the new bounds. Debounce so it fires once the
        // rotation animation settles, not on every layout pass.
        if b.size != lastBoundsSize {
            let firstLayout = lastBoundsSize == .zero
            lastBoundsSize = b.size
            if !firstLayout { scheduleDrawableReset() }
        }
        // Keep VLC's own subview glued to videoView whatever it installed.
        for sub in videoView.subviews {
            sub.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if sub.frame != videoView.bounds { sub.frame = videoView.bounds }
        }
    }

    private func scheduleDrawableReset() {
        drawableResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let player = self.player, self.window != nil,
                  player.media != nil else { return }
            // Reattaching the SAME view does not recreate libVLC's vout:
            // picture stays frozen at the old size while audio continues
            // (known MobileVLCKit rotation/black-screen behaviour). Swap
            // in a FRESH drawable view and bounce pause/play so libVLC
            // builds a new vout at the landscape bounds.
            let wasPlaying = player.isPlaying
            let fresh = UIView()
            fresh.backgroundColor = .black
            fresh.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            fresh.frame = self.videoView.frame
            self.addSubview(fresh)
            player.drawable = fresh
            self.videoView.removeFromSuperview()
            self.videoView = fresh
            self.setNeedsLayout(); self.layoutIfNeeded()
            player.scaleFactor = 0
            if wasPlaying {
                player.pause()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.player?.play()
                }
            }
        }
        drawableResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }


    private func applyRatio(_ ratio: String?) {
        guard appliedRatio != ratio else { return }
        appliedRatio = ratio
        if let ratio {
            player?.videoAspectRatio = UnsafeMutablePointer(mutating: (ratio as NSString).utf8String)
        } else {
            player?.videoAspectRatio = nil
        }
        player?.scaleFactor = 0
    }
}

struct VideoSurface: UIViewRepresentable {
    let controller: VLCController
    let aspectMode: Int
    func makeUIView(context: Context) -> VideoContainerView {
        let v = VideoContainerView()
        v.player = controller.player
        controller.player.drawable = v.videoView
        v.aspectMode = aspectMode
        return v
    }
    func updateUIView(_ v: VideoContainerView, context: Context) {
        v.player = controller.player
        v.aspectMode = aspectMode
        v.setNeedsLayout()
        v.layoutIfNeeded()
    }
}

// MARK: - Gesture overlay (UIKit: reliable single/double/long-press, physical sides)

struct GestureOverlay: UIViewRepresentable {
    var onSingleTap: () -> Void
    var onDoubleTapLeft: () -> Void
    var onDoubleTapRight: () -> Void
    var onLongPressRight: (Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let c = context.coordinator
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single(_:)))
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.long(_:)))
        long.minimumPressDuration = 0.45
        v.addGestureRecognizer(single)
        v.addGestureRecognizer(double)
        v.addGestureRecognizer(long)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        var parent: GestureOverlay
        init(parent: GestureOverlay) { self.parent = parent }
        @objc func single(_ g: UITapGestureRecognizer) { parent.onSingleTap() }
        @objc func double(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            // Physical left/right halves (x grows rightwards regardless of RTL).
            if g.location(in: v).x < v.bounds.width / 2 { parent.onDoubleTapLeft() }
            else { parent.onDoubleTapRight() }
        }
        @objc func long(_ g: UILongPressGestureRecognizer) {
            guard let v = g.view else { return }
            let right = g.location(in: v).x >= v.bounds.width / 2
            switch g.state {
            case .began: if right { parent.onLongPressRight(true) }
            case .ended, .cancelled, .failed: parent.onLongPressRight(false)
            default: break
            }
        }
    }
}

// MARK: - Player screen

struct PlayerView: View {
    @EnvironmentObject var api: API
    @Environment(\.dismiss) var dismiss
    let url: URL
    let title: String
    let live: Bool

    @StateObject private var ctl = VLCController()
    @State private var aspect = 0
    @State private var indicator = ""
    @State private var controlsVisible = true
    @State private var rotationLocked = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideWork: DispatchWorkItem?

    private var aspectName: String { ["⛶ ملاءمة", "⛶ ملء", "⛶ تمدد"][aspect] }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s); let h = t / 3600, m = t % 3600 / 60, x = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }

    private func showIndicator(_ t: String) {
        indicator = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if indicator == t { indicator = "" }
        }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem {
            if ctl.playing && !scrubbing { controlsVisible = false }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func showControls() {
        controlsVisible = true
        scheduleHide()
    }

    private func setRotationLock(_ locked: Bool) {
        rotationLocked = locked
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        var mask: UIInterfaceOrientationMask = .allButUpsideDown
        if locked, let o = scene?.interfaceOrientation {
            switch o {
            case .portrait: mask = .portrait
            case .landscapeLeft: mask = .landscapeLeft
            case .landscapeRight: mask = .landscapeRight
            default: mask = .allButUpsideDown
            }
        }
        AppDelegate.orientationLock = mask
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene?.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        showIndicator(locked ? "🔒 التدوير مقفل" : "🔓 التدوير تلقائي")
    }

    var body: some View {
        // Only the video/gesture layers ignore the safe area. The controls
        // live INSIDE it: previously the whole GeometryReader ignored the
        // safe area inside a NavigationStack, so the stack overflowed the
        // screen symmetrically (top bar above, seek bar below) and
        // geo.safeAreaInsets read as zero.
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                VideoSurface(controller: ctl, aspectMode: aspect)
                    .ignoresSafeArea()
                GestureOverlay(
                    onSingleTap: { controlsVisible ? (controlsVisible = false) : showControls() },
                    onDoubleTapLeft: { ctl.seekBy(-10); showIndicator("⏪ 10"); showControls() },
                    onDoubleTapRight: { ctl.seekBy(10); showIndicator("⏩ 10"); showControls() },
                    onLongPressRight: { pressing in
                        if pressing { ctl.setRate(1.5); showIndicator("1.5x ⏩") }
                        else { ctl.setRate(1); showIndicator("1x") }
                    }
                )
                .ignoresSafeArea()
                if ctl.buffering && !ctl.failed {
                    ProgressView().tint(.yellow).scaleEffect(1.6)
                        .allowsHitTesting(false)
                }
                if !indicator.isEmpty {
                    Text(indicator).font(.system(size: 40, weight: .bold))
                        .foregroundColor(.yellow).shadow(radius: 8)
                        .allowsHitTesting(false)
                }
                if controlsVisible {
                    controls(landscape: landscape)
                }
                if ctl.failed {
                    VStack(spacing: 12) {
                        Text("تعذر التشغيل").bold()
                        Text(api.mask(url)).font(.footnote).multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("إعادة المحاولة") { ctl.retry() }
                            Button("رجوع") { dismiss() }
                        }
                    }
                    .foregroundColor(.white)
                    .padding().background(Color(red: 0.16, green: 0.04, blue: 0.03).opacity(0.95))
                    .cornerRadius(16).padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: geo.size) { _ in showControls() }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.orientationDidChangeNotification)) { _ in
                // GeometryReader size change alone did not reliably
                // re-show controls on rotation; force it, and again
                // after the rotation animation settles.
                showControls()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showControls() }
            }
        }
        .statusBarHidden(true)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            ctl.start(url: url, fallback: live ? m3u8Fallback : nil)
            scheduleHide()
        }
        .onDisappear {
            hideWork?.cancel()
            ctl.stop()
            if rotationLocked { setRotationLock(false) }
        }
        .onChange(of: ctl.playing) { _ in scheduleHide() }
    }

    private var m3u8Fallback: URL? {
        var s = url.absoluteString
        if s.hasSuffix(".ts") { s = String(s.dropLast(3)) + ".m3u8" }
        return URL(string: s)
    }

    @ViewBuilder
    private func controls(landscape: Bool) -> some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 14) {
                Button("› رجوع") { dismiss() }
                Text(title).lineLimit(1).bold()
                Spacer()
                Button(aspectName) {
                    aspect = (aspect + 1) % 3
                    showIndicator(aspectName)
                    showControls()
                }
                Button(rotationLocked ? "🔒 تدوير" : "🔓 تدوير") {
                    setRotationLock(!rotationLocked)
                    showControls()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, landscape ? 14 : 22)
            .padding(.bottom, landscape ? 6 : 10)
            .background(LinearGradient(colors: [.black.opacity(0.75), .clear],
                                       startPoint: .top, endPoint: .bottom))

            Spacer()

            // Center transport
            HStack(spacing: landscape ? 44 : 30) {
                Button { ctl.seekBy(-10); showIndicator("⏪ 10"); showControls() } label: {
                    Text("⏪").font(.system(size: 30))
                }
                Button {
                    ctl.togglePlay()
                    showControls()
                } label: {
                    Text(ctl.playing ? "⏸" : "▶")
                        .font(.system(size: landscape ? 32 : 44))
                        .frame(width: landscape ? 56 : 76, height: landscape ? 56 : 76)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.yellow.opacity(0.7)))
                }
                Button { ctl.seekBy(10); showIndicator("⏩ 10"); showControls() } label: {
                    Text("⏩").font(.system(size: 30))
                }
            }
            .padding(.bottom, landscape ? 6 : 14)

            // Bottom seek bar — always present, compact in landscape
            HStack(spacing: 10) {
                Text(fmt(scrubbing ? scrubValue : ctl.current))
                    .font(.caption.monospacedDigit())
                Slider(
                    value: Binding(
                        get: { ctl.duration > 0 ? (scrubbing ? scrubValue : ctl.current) : 0 },
                        set: { scrubValue = $0 }
                    ),
                    in: 0...max(ctl.duration, 1),
                    onEditingChanged: { editing in
                        if editing {
                            scrubbing = true
                            scrubValue = ctl.current
                            hideWork?.cancel()
                        } else {
                            ctl.seek(to: scrubValue)
                            scrubbing = false
                            showControls()
                        }
                    }
                )
                .tint(.yellow)
                .disabled(ctl.duration <= 0)
                Text(live && ctl.duration <= 0 ? "مباشر" : fmt(ctl.duration))
                    .font(.caption.monospacedDigit())
            }
            .padding(.horizontal, 16)
            .padding(.top, landscape ? 4 : 8)
            .padding(.bottom, landscape ? 14 : 24)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)],
                                       startPoint: .top, endPoint: .bottom))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
    }
}
