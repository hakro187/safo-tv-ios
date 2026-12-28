import SwiftUI
import AVFoundation

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    func makeUIView(context: Context) -> PlayerUIView { PlayerUIView(player: player) }
    func updateUIView(_ v: PlayerUIView, context: Context) { v.layerGravity = gravity }
}
final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var layerGravity: AVLayerVideoGravity = .resizeAspect { didSet { playerLayer.videoGravity = layerGravity } }
    init(player: AVPlayer) {
        super.init(frame: .zero)
        backgroundColor = .black
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
    }
    required init?(coder: NSCoder) { fatalError() }
}

struct PlayerView: View {
    @EnvironmentObject var api: API
    @Environment(\.dismiss) var dismiss
    let url: URL
    let title: String
    let live: Bool
    @State private var player: AVPlayer?
    @State private var playing = true
    @State private var current: Double = 0
    @State private var duration: Double = 0
    @State private var seeking = false
    @State private var aspect = 0
    @State private var indicator = ""
    @State private var errorText: String?
    @State private var controlsVisible = true
    @State private var timeObserver: Any?
    @State private var statusObserver: NSKeyValueObservation?

    private var gravity: AVLayerVideoGravity {
        [.resizeAspect, .resizeAspectFill, .resize][aspect]
    }
    private var aspectName: String { ["⛶ ملاءمة", "⛶ ملء", "⛶ تمدد"][aspect] }
    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s); let h = t / 3600, m = t % 3600 / 60, x = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }
    private func showIndicator(_ t: String) {
        indicator = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { if indicator == t { indicator = "" } }
    }
    private func seek(_ delta: Double) {
        guard let player else { return }
        let t = max(0, player.currentTime().seconds + delta)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        showIndicator(delta > 0 ? "⏩ 10" : "⏪ 10")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                PlayerLayerView(player: player, gravity: gravity).ignoresSafeArea()
            }
            // Gesture zones: double-tap sides ±10s, hold right 1.5x, single tap controls.
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { seek(-10) }
                    .onTapGesture { controlsVisible.toggle() }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { seek(10) }
                    .onTapGesture { controlsVisible.toggle() }
                    .onLongPressGesture(minimumDuration: 0.45, pressing: { pressing in
                        guard let player else { return }
                        if pressing { player.rate = 1.5; showIndicator("1.5x ⏩") }
                        else if player.rate != 0 { player.rate = 1; showIndicator("1x") }
                    }, perform: {})
            }
            .padding(.vertical, 80)
            if !indicator.isEmpty {
                Text(indicator).font(.system(size: 42, weight: .bold)).foregroundColor(.yellow)
                    .shadow(radius: 8)
            }
            if controlsVisible {
                VStack {
                    HStack {
                        Button("› رجوع") { dismiss() }
                        Text(title).lineLimit(1).bold()
                        Spacer()
                        Button(aspectName) { aspect = (aspect + 1) % 3 }
                    }
                    .padding()
                    .background(LinearGradient(colors: [.black.opacity(0.7), .clear],
                                               startPoint: .top, endPoint: .bottom))
                    Spacer()
                    HStack(spacing: 12) {
                        Button(playing ? "⏸" : "▶") {
                            guard let player else { return }
                            if playing { player.pause() } else { player.play() }
                            playing.toggle()
                        }.font(.title2)
                        Text(fmt(current)).font(.caption.monospacedDigit())
                        Slider(value: Binding(
                            get: { duration > 0 ? current / duration : 0 },
                            set: { v in
                                seeking = true
                                player?.seek(to: CMTime(seconds: v * duration, preferredTimescale: 600)) { _ in seeking = false }
                            }), in: 0...1)
                        .tint(.yellow)
                        Text(live ? "مباشر" : fmt(duration)).font(.caption.monospacedDigit())
                    }
                    .padding()
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.75)],
                                               startPoint: .top, endPoint: .bottom))
                }
                .foregroundColor(.white)
            }
            if let errorText {
                VStack(spacing: 10) {
                    Text("تعذر التشغيل").bold()
                    Text(errorText).font(.footnote).multilineTextAlignment(.center)
                    Button("رجوع") { dismiss() }
                }
                .padding().background(Color(red: 0.16, green: 0.04, blue: 0.03).opacity(0.95))
                .cornerRadius(16).padding()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { start() }
        .onDisappear { stop() }
    }
    private func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        player = p
        statusObserver = item.observe(\.status, options: [.new]) { item, _ in
            DispatchQueue.main.async {
                if item.status == .failed {
                    errorText = "صيغة لا يدعمها مشغل آبل (MKV/AVI أو صوت AC3/DTS مثلًا).\n\(api.mask(url))"
                } else if item.status == .readyToPlay, live,
                          let range = item.seekableTimeRanges.last?.timeRangeValue {
                    let end = CMTimeGetSeconds(range.start + range.duration)
                    if end.isFinite, end > 3 {
                        p.seek(to: CMTime(seconds: end - 2, preferredTimescale: 600))
                    }
                }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { t in
            if !seeking { current = t.seconds }
            if let d = p.currentItem?.duration.seconds, d.isFinite { duration = d }
            playing = p.rate != 0
        }
        p.play()
    }
    private func stop() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        statusObserver?.invalidate()
        player?.pause()
        player = nil
    }
}
