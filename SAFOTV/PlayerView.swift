import SwiftUI
import AVFoundation
import AVKit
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
    /// Display aspect (w/h) of the playing video, 16:9 until known.
    /// Drives exact-fit canvas scaling in VLCPlayerView (v11).
    @Published var videoAspect: Double = 16.0 / 9.0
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
        let options: [String: Any] = [
            "http-user-agent": "IPTVSmartersPlayer",
            "network-caching": 2000
        ]
        media.addOptions(options)
        player.media = media
        player.rate = 1
        player.play()
    }

    // Rotation NEVER stops/restarts media and never touches the
    // drawable (v9 transform rotation, see VLCPlayerView).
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
        let vs = player.videoSize
        if vs.width > 0, vs.height > 0 {
            let a = Double(vs.width / vs.height)
            if abs(a - videoAspect) > 0.01 { videoAspect = a }
        }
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
    private var ratioStorage: NSString?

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
        // v9: NO drawable swap and NO bounds change on rotation. The
        // interface stays portrait and the surface rotates by
        // transform, so this view's bounds are constant for the whole
        // playback (live, movies, series alike).
        // Keep VLC's own subview glued to videoView whatever it installed.
        for sub in videoView.subviews {
            sub.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if sub.frame != videoView.bounds { sub.frame = videoView.bounds }
        }
    }



    private func applyRatio(_ ratio: String?) {
        guard appliedRatio != ratio else { return }
        appliedRatio = ratio
        if let ratio {
            ratioStorage = ratio as NSString
            player?.videoAspectRatio = UnsafeMutablePointer(mutating: ratioStorage!.utf8String)
        } else {
            ratioStorage = nil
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
        // No layoutIfNeeded here: forcing layout inside SwiftUI's update
        // pass can recurse during rotation and freeze the whole screen.
        v.setNeedsLayout()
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

struct VLCPlayerView: View {
    var onSwitchToAV: (() -> Void)? = nil
    var badgeText: String = "المشغل: VLC"
    @EnvironmentObject var api: API
    @Environment(\.dismiss) var dismiss
    let url: URL
    let title: String
    let live: Bool

    @StateObject private var ctl = VLCController()
    @State private var aspect = 0 // v11: exact-fit default, no cropping (fill/stretch manual only)
    @State private var indicator = ""
    @State private var controlsVisible = true
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideWork: DispatchWorkItem?
    // Physical device orientation drives the surface transform (v9).
    // The interface itself stays portrait (OrientationLock), so the
    // libVLC drawable bounds NEVER change on rotation — for live,
    // movies and series alike. Angle 0 = portrait, ±90 = landscape.
    @State private var surfaceAngle: Double = 0

    private var isLandscape: Bool { surfaceAngle != 0 }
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

    private func applyDeviceOrientation(_ o: UIDeviceOrientation) {
        let target: Double
        switch o {
        case .landscapeLeft: target = 90    // v10: signs flipped — v9 picture was upside down both ways
        case .landscapeRight: target = -90
        case .portrait: target = 0
        default: return // face up/down, upside down: keep current
        }
        guard target != surfaceAngle else { return }
        withAnimation(.easeInOut(duration: 0.35)) { surfaceAngle = target }
        showControls()
    }

    var body: some View {
        GeometryReader { geo in
            // Interface is locked portrait: geo is short x long.
            let shortSide = min(geo.size.width, geo.size.height)
            let longSide = max(geo.size.width, geo.size.height)
            ZStack {
                Color.black.ignoresSafeArea()
                // Video canvas: CONSTANT long x short bounds for the
                // whole playback (drawable never resizes on rotation).
                // libVLC aspect-fits the picture INSIDE this canvas, so
                // a 16:9 live picture is pillarboxed to short*16/9 wide
                // inside the ~2.16:1 canvas. v10 scaled the canvas by
                // short/long in portrait, making that picture small
                // (not full width), and its fill default cropped the
                // picture beyond the screen edges in landscape.
                // v11 exact-fit: portrait scale makes the FITTED
                // picture exactly screen-width (canvas black overflow
                // is clipped, picture itself stays inside bounds);
                // landscape scale 1 = picture fitted inside the full
                // screen rect, nothing cropped or outside. Fill/stretch
                // (manual only) cover the canvas, so short/long there.
                let fittedPictureWidth = min(longSide, shortSide * ctl.videoAspect)
                let portraitScale = aspect == 0
                    ? shortSide / fittedPictureWidth
                    : shortSide / longSide
                VideoSurface(controller: ctl, aspectMode: aspect)
                    .frame(width: longSide, height: shortSide)
                    .rotationEffect(.degrees(surfaceAngle))
                    .scaleEffect(isLandscape ? 1 : portraitScale)
                // Gestures + controls rotate with the surface; their
                // frame swaps dimensions (they are not the drawable),
                // so left/right halves stay correct in both poses.
                ZStack {
                    GestureOverlay(
                        onSingleTap: { controlsVisible ? (controlsVisible = false) : showControls() },
                        onDoubleTapLeft: { ctl.seekBy(-10); showIndicator("⏪ 10"); showControls() },
                        onDoubleTapRight: { ctl.seekBy(10); showIndicator("⏩ 10"); showControls() },
                        onLongPressRight: { pressing in
                            if pressing { ctl.setRate(1.5); showIndicator("1.5x ⏩") }
                            else { ctl.setRate(1); showIndicator("1x") }
                        }
                    )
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
                        controls(landscape: isLandscape)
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
                .frame(width: isLandscape ? longSide : shortSide,
                       height: isLandscape ? shortSide : longSide)
                .rotationEffect(.degrees(surfaceAngle))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            OrientationLock.shared.setPortraitLocked(true)
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            applyDeviceOrientation(UIDevice.current.orientation)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            ctl.start(url: url, fallback: live ? m3u8Fallback : nil)
            scheduleHide()
        }
        .onDisappear {
            hideWork?.cancel()
            ctl.stop()
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            OrientationLock.shared.setPortraitLocked(false)
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.orientationDidChangeNotification)) { _ in
            applyDeviceOrientation(UIDevice.current.orientation)
        }
        .onChange(of: ctl.playing) { _ in scheduleHide() }
    }

    private var m3u8Fallback: URL? { PlayerView.replacingExtension(of: url, with: "m3u8") }

    @ViewBuilder
    private func controls(landscape: Bool) -> some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 14) {
                Button("› رجوع") { dismiss() }
                Text(title).lineLimit(1).bold()
                Text(badgeText).font(.footnote).foregroundColor(.yellow)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.black.opacity(0.65)).cornerRadius(10)
                Spacer()
                if let onSwitchToAV {
                    Button("مشغل آبل") { onSwitchToAV() }
                }
                Button(aspectName) {
                    aspect = (aspect + 1) % 3
                    showIndicator(aspectName)
                    showControls()
                }
            }
            .padding(.horizontal, landscape ? 52 : 20)
            .padding(.top, landscape ? 14 : 54)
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
            .padding(.horizontal, landscape ? 52 : 16)
            .padding(.top, landscape ? 4 : 8)
            .padding(.bottom, landscape ? 14 : 34)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)],
                                       startPoint: .top, endPoint: .bottom))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
    }
}

// MARK: - Hybrid player: Apple's official player first, VLC fallback
//
// Safo's call: use AVPlayerViewController (native controls; Apple handles
// rotation/fullscreen/seek) wherever AVPlayer can decode, and keep VLCKit
// only for what AVPlayer cannot: MKV/AVI/etc., AC3/DTS audio inside mp4,
// and live streams whose HLS rendition is audio-only in AVPlayer (the
// original live bug -- likely a video codec AVPlayer rejects, e.g. MPEG-2
// or an unsupported HEVC profile in the TS segments; we cannot inspect the
// provider's segments without his credentials, so detection is runtime).
//
// Routing (v9):
//   live  -> VLC directly on raw .ts. Apple player removed from live
//            entirely (does not play safo's channels; manual switch
//            every time was the complaint).
//   mp4/m4v/mov/m3u8 VOD -> AVPlayer; on failure (e.g. AC3/DTS), VLC.
//   other containers -> VLC directly.
// Manual switch buttons remain for VOD only.

struct AVPlayerScreen: UIViewControllerRepresentable {
    let url: URL
    let live: Bool
    var onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeUIViewController(context: Context) -> UIViewController {
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": "IPTVSmartersPlayer"]
        ])
        let item = AVPlayerItem(asset: asset)
        if live {
            item.preferredForwardBufferDuration = 2
        }
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = !live
        let vc = AVPlayerViewController()
        vc.player = player
        vc.delegate = context.coordinator
        vc.showsPlaybackControls = true
        vc.videoGravity = .resizeAspect
        vc.allowsPictureInPicturePlayback = true
        // Presented modally full-screen by UIKit (fullScreenCover);
        // do NOT also auto-enter native fullscreen -- double
        // presentation inside a NavigationStack push was a prime
        // rotation-freeze suspect. Apple owns controls/rotation here.
        vc.entersFullScreenWhenPlaybackBegins = false
        // Diagnostic badge: which engine is actually playing. Lives in
        // contentOverlayView so it survives native fullscreen/rotation.
        if let overlay = vc.contentOverlayView {
            let badge = UILabel()
            badge.text = "  المشغل: آبل  "
            badge.font = .boldSystemFont(ofSize: 13)
            badge.textColor = .yellow
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
            badge.layer.cornerRadius = 8
            badge.clipsToBounds = true
            badge.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 10),
                badge.leadingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 12)
            ])
        }
        context.coordinator.viewController = vc
        context.coordinator.attach(player: player, item: item, live: live)
        // Known-good structure: plain UIKit container VC with the
        // AVPlayerViewController as a proper child (addChild /
        // didMove), pinned to all edges. Returning the player VC
        // directly as a SwiftUI representable inside a nav push is
        // not the structure Apple documents.
        let container = UIViewController()
        container.view.backgroundColor = .black
        container.addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        container.view.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
            vc.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor)
        ])
        vc.didMove(toParent: container)
        player.play()
        return container
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {
        context.coordinator.onFailure = onFailure
    }

    static func dismantleUIViewController(_ vc: UIViewController,
                                          coordinator: Coordinator) {
        coordinator.detach()
        coordinator.viewController?.player?.pause()
        coordinator.viewController?.player = nil
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var onFailure: (String) -> Void
        private var fired = false
        private var observations: [NSKeyValueObservation] = []
        private var timeObserver: Any?
        private weak var player: AVPlayer?
        private var startedAt = Date()
        private var sawVideo = false
        weak var viewController: AVPlayerViewController?

        init(onFailure: @escaping (String) -> Void) { self.onFailure = onFailure }

        func attach(player: AVPlayer, item: AVPlayerItem, live: Bool) {
            self.player = player
            startedAt = Date()
            observations.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard let self else { return }
                if item.status == .failed { self.fire("فشل تحميل آبل") }
                if item.status == .readyToPlay, !live {
                    // Definitive audio-only for FILE assets (mp4 etc.):
                    // tracks loaded, none is video. NEVER apply this to
                    // HLS: AVURLAsset.tracks is always empty for .m3u8
                    // playlists, which made every live channel switch to
                    // VLC instantly (v4 rotation bug persisted). Live is
                    // judged by presentationSize in the watchdog below.
                    let asset = item.asset
                    asset.loadValuesAsynchronously(forKeys: ["tracks"]) {
                        DispatchQueue.main.async {
                            var error: NSError?
                            guard asset.statusOfValue(forKey: "tracks", error: &error) == .loaded
                            else { return }  // not loaded yet: watchdog decides
                            if asset.tracks(withMediaType: .video).isEmpty {
                                self.fire("آبل: صوت بدون صورة")
                            }
                        }
                    }
                }
            })
            observations.append(player.observe(\.currentItem, options: [.new]) { [weak self] player, _ in
                if player.currentItem == nil { self?.fire("آبل: لا يوجد عنصر") }
            })
            // Audio-only / stall watchdog: if time advances for a while
            // but no picture ever appears, or nothing starts at all,
            // hand over to VLC instead of leaving safo with sound only.
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 1, preferredTimescale: 1),
                queue: .main) { [weak self] time in
                guard let self, !self.fired, let player = self.player else { return }
                if player.currentItem?.presentationSize != .zero,
                   player.currentItem?.presentationSize != nil {
                    self.sawVideo = true
                    return
                }
                let elapsed = Date().timeIntervalSince(self.startedAt)
                let playing = player.rate > 0 && time.seconds > 5
                if playing && elapsed > 12 && !self.sawVideo {
                    self.fire("آبل: صوت بدون صورة")
                } else if elapsed > 30 && time.seconds < 1 {
                    self.fire("آبل: ما بدأ التشغيل")
                }
            }
        }

        func detach() {
            observations.forEach { $0.invalidate() }
            observations = []
            if let timeObserver, let player {
                player.removeTimeObserver(timeObserver)
            }
            timeObserver = nil
        }

        private func fire(_ reason: String) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.fired else { return }
                self.fired = true
                self.onFailure(reason)
            }
        }
    }
}

struct PlayerView: View {
    @Environment(\.dismiss) var dismiss
    let url: URL
    let title: String
    let live: Bool

    private enum Engine { case apple, vlc }

    /// Swap path extension preserving any query/fragment.
    static func replacingExtension(of url: URL, with ext: String) -> URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.path = (c.path as NSString).deletingPathExtension + "." + ext
        return c.url
    }
    @State private var engine: Engine
    @State private var autoSwitched = false
    @State private var switchReason = ""

    /// URL AVPlayer can attempt, or nil if VLC-only. Live channels are
    /// ALWAYS VLC (v9, safo's call: Apple player does not play his live
    /// channels and he had to switch manually every time). AVPlayer
    /// remains first choice only for VOD containers it can decode.
    private var appleURL: URL? {
        if live { return nil }
        let ext = url.pathExtension.lowercased()
        return ["mp4", "m4v", "mov", "m3u8"].contains(ext) ? url : nil
    }

    init(url: URL, title: String, live: Bool) {
        self.url = url
        self.title = title
        self.live = live
        let ext = url.pathExtension.lowercased()
        let appleFirst = !live && ["mp4", "m4v", "mov", "m3u8"].contains(ext)
        _engine = State(initialValue: appleFirst ? .apple : .vlc)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if engine == .apple, let appleURL {
                AVPlayerScreen(url: appleURL, live: live) { reason in
                    autoSwitched = true
                    switchReason = reason
                    engine = .vlc
                }
                .ignoresSafeArea()
                // Minimal overlay; native controls do the rest. In native
                // fullscreen this overlay is gone and Apple's own done
                // button returns here.
                VStack {
                    HStack(spacing: 14) {
                        Button("› رجوع") { dismiss() }
                        Text(title).lineLimit(1).bold()
                        Spacer()
                        Button("مشغل بديل VLC") { engine = .vlc }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .background(LinearGradient(colors: [.black.opacity(0.7), .clear],
                                               startPoint: .top, endPoint: .bottom))
                    Spacer()
                }
            } else {
                VLCPlayerView(
                    onSwitchToAV: appleURL == nil ? nil : { engine = .apple },
                    badgeText: autoSwitched ? "المشغل: VLC — \(switchReason)" : "المشغل: VLC",
                    url: live ? (PlayerView.replacingExtension(of: url, with: "ts") ?? url) : url,
                    title: title, live: live)
            }
        }
        .statusBarHidden(true)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
    }
}
