import SwiftUI

let gold = Color(red: 0.91, green: 0.76, blue: 0.42)

/// Player is presented MODALLY (fullScreenCover), never pushed in the
/// NavigationStack: a pushed player + AVPlayerViewController native
/// fullscreen + custom orientation handling froze/disappeared on
/// rotation in both engines (v2-v5). Modal presentation is the
/// structure Apple documents for video players.
struct PlayRequest: Identifiable {
    let id = UUID()
    let url: URL; let title: String; let live: Bool
}

extension View {
    func playerCover(_ req: Binding<PlayRequest?>) -> some View {
        fullScreenCover(item: req) { r in
            PlayerView(url: r.url, title: r.title, live: r.live)
        }
    }
}

struct Bg: View {
    var body: some View {
        // Root cause of landscape UI flying off-screen: a resizable
        // scaledToFill image with NO frame sizes the ZStack to the
        // image's filled size (taller/wider than the screen in
        // landscape), pushing every screen's content out of bounds.
        // Pin the background to the exact geometry and clip it.
        GeometryReader { geo in
            ZStack {
                Color.black
                // v8 background is brighter with the honeycomb reaching
                // further down and the heart design in the center, so
                // the overlay is much lighter than v7 (was opacity 0.8
                // + gradient to black 0.92, which buried it). Cards and
                // fields carry their own dark glass for readability.
                Image("bg").resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped().opacity(0.96)
                LinearGradient(colors: [.black.opacity(0.0), .black.opacity(0.16), .black.opacity(0.42)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

/// Realistic honey flowing over a card's top frame (v9, approved
/// mockup): a glossy pool along the top border with a few elegant
/// drips of varying lengths. Drawn as one smooth path so the honey
/// reads as a single liquid mass, not separate capsules. Drip
/// positions vary per card via `seed` (title hash) like the mockup.
struct HoneyDrips: View {
    var seed: Int = 0

    private var honey: LinearGradient {
        LinearGradient(colors: [Color(red: 1, green: 0.88, blue: 0.50),
                                Color(red: 0.98, green: 0.72, blue: 0.16),
                                Color(red: 0.88, green: 0.55, blue: 0.06),
                                Color(red: 0.72, green: 0.42, blue: 0.03)],
                       startPoint: .top, endPoint: .bottom)
    }

    // Deterministic pseudo-random from seed + index (stable per card).
    private func rnd(_ i: Int) -> CGFloat {
        var x = UInt64(bitPattern: Int64(seed &* 2654435761 &+ i &* 40503 &+ 12345))
        x ^= x >> 13; x &*= 0x5bd1e995; x ^= x >> 15
        return CGFloat(x % 1000) / 1000
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            // 4 drips: (x fraction, length, half-width), varied by seed.
            let base: [CGFloat] = [0.16, 0.42, 0.66, 0.88]
            let drips: [(CGFloat, CGFloat, CGFloat)] = base.enumerated().map { i, bx in
                (bx + (rnd(i) - 0.5) * 0.10,
                 16 + rnd(i + 10) * 22,
                 7 + rnd(i + 20) * 5)
            }
            ZStack(alignment: .topLeading) {
                HoneyPath(drips: drips).fill(honey)
                // Gloss: bright specular streak along the pool top.
                HoneyPath(drips: drips)
                    .stroke(Color.white.opacity(0.55), lineWidth: 1.6)
                    .offset(y: 1.2)
                    .mask(LinearGradient(colors: [.white, .clear],
                                         startPoint: .top, endPoint: .bottom)
                        .frame(height: 16))
                // Droplet bulbs + gloss dots at drip tips.
                ForEach(Array(drips.enumerated()), id: \.offset) { _, d in
                    Circle().fill(honey)
                        .frame(width: d.2 * 1.7, height: d.2 * 1.7)
                        .position(x: w * d.0, y: 9 + d.1)
                    Circle().fill(Color.white.opacity(0.65))
                        .frame(width: 3, height: 3)
                        .position(x: w * d.0 - d.2 * 0.35, y: 6 + d.1)
                }
            }
        }
        .frame(height: 52)
        .opacity(0.97)
    }
}

/// One liquid shape: pool band across the top, bottom edge dipping
/// into smooth drip tongues at the given positions.
struct HoneyPath: Shape {
    var drips: [(CGFloat, CGFloat, CGFloat)] // (x fraction, length, half-width)
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let pool: CGFloat = 9 // pool thickness at the border
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: pool))
        // Walk right-to-left along the pool's bottom edge, bulging
        // down into a rounded tongue at each drip.
        let sorted = drips.sorted { $0.0 > $1.0 }
        var cursor = w
        for d in sorted {
            let cx = w * d.0, len = d.1, hw = d.2
            let right = cx + hw * 1.9, left = cx - hw * 1.9
            p.addCurve(to: CGPoint(x: right, y: pool),
                       control1: CGPoint(x: cursor - (cursor - right) * 0.4, y: pool + 2.5),
                       control2: CGPoint(x: right + hw, y: pool + 1))
            p.addCurve(to: CGPoint(x: cx, y: pool + len),
                       control1: CGPoint(x: cx + hw, y: pool + len * 0.45),
                       control2: CGPoint(x: cx + hw * 0.85, y: pool + len * 0.9))
            p.addCurve(to: CGPoint(x: left, y: pool),
                       control1: CGPoint(x: cx - hw * 0.85, y: pool + len * 0.9),
                       control2: CGPoint(x: cx - hw, y: pool + len * 0.45))
            cursor = left
        }
        p.addCurve(to: CGPoint(x: 0, y: pool),
                   control1: CGPoint(x: cursor * 0.6, y: pool + 2.5),
                   control2: CGPoint(x: cursor * 0.3, y: pool + 1))
        p.closeSubpath()
        return p
    }
}


struct GlassCard: View {
    var icon: String; var title: String; var en: String = ""
    var body: some View {
        ZStack(alignment: .leading) {
            Text("🫁").font(.system(size: 64)).opacity(0.16).offset(x: 56)
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(Circle().stroke(gold.opacity(0.8), lineWidth: 1))
                        .frame(width: 58, height: 58)
                        .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
                    Text(icon).font(.system(size: 26))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 21, weight: .bold)).foregroundColor(Color(red: 0.96, green: 0.92, blue: 0.82))
                    if !en.isEmpty {
                        Text(en).font(.system(size: 11)).tracking(4).foregroundColor(gold.opacity(0.85))
                    }
                }
                Spacer()
                Text("‹").font(.system(size: 26)).foregroundColor(gold)
            }
            .padding(18)
        }
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.06).opacity(0.68),
                                            Color.black.opacity(0.52)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(alignment: .top) {
            // Honey dripping around the card frame (v8): a glossy
            // honey band along the top border with drips of varying
            // lengths hanging down, longest near the sides so text
            // and icons stay clear. Overlay only: no layout shift,
            // hit testing untouched.
            HoneyDrips(seed: title.hashValue).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(gold.opacity(0.75), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
    }
}

struct ContentView: View {
    @EnvironmentObject var api: API
    @State private var checking = true
    var body: some View {
        ZStack {
            Bg()
            if checking {
                ProgressView().tint(gold)
            } else if api.loggedIn {
                HomeView()
            } else {
                LoginView()
            }
        }
        .task {
            if !api.server.isEmpty && !api.user.isEmpty && !api.pass.isEmpty {
                try? await api.auth()
            }
            checking = false
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var api: API
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        ScrollView {
        VStack(spacing: 14) {
            Spacer(minLength: 12)
            Text("SAFO TV").font(.system(size: 40, weight: .bold)).tracking(3).foregroundColor(gold)
            Text("honey").foregroundColor(gold.opacity(0.85))
            if let error { Text(error).foregroundColor(.red.opacity(0.9)).multilineTextAlignment(.center) }
            TextField("السيرفر (مثال: http://host)", text: $server)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .padding().background(Color.black.opacity(0.6)).cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.6)))
            TextField("اسم المستخدم", text: $user)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding().background(Color.black.opacity(0.6)).cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.6)))
            SecureField("كلمة المرور", text: $pass)
                .padding().background(Color.black.opacity(0.6)).cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.6)))
            Button {
                Task {
                    busy = true; error = nil
                    api.server = API.normServer(server)
                    api.user = user.trimmingCharacters(in: .whitespaces)
                    api.pass = pass
                    do { try await api.auth(); api.save() }
                    catch { self.error = error.localizedDescription }
                    busy = false
                }
            } label: {
                if busy { ProgressView().tint(.black) }
                else { Text("دخول").font(.headline) }
            }
            .frame(maxWidth: .infinity).padding()
            .background(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.47),
                                                 Color(red: 0.85, green: 0.6, blue: 0.12)],
                                       startPoint: .top, endPoint: .bottom))
            .foregroundColor(Color(red: 0.14, green: 0.09, blue: 0.01))
            .cornerRadius(16)
            Spacer(minLength: 12)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22).padding(.vertical, 16)
        }
        .onAppear { server = api.server; user = api.user }
    }
}

struct HomeView: View {
    @Environment(\.verticalSizeClass) var vSize
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Color.clear.frame(height: vSize == .compact ? 8 : 96)
                    NavigationLink { CategoriesView(type: 0) } label: {
                        GlassCard(icon: "📺", title: "القنوات", en: "CHANNELS")
                    }
                    NavigationLink { CategoriesView(type: 1) } label: {
                        GlassCard(icon: "🎬", title: "أفلام", en: "MOVIES")
                    }
                    NavigationLink { CategoriesView(type: 2) } label: {
                        GlassCard(icon: "📼", title: "مسلسلات", en: "SERIES")
                    }
                    NavigationLink { SettingsView() } label: {
                        GlassCard(icon: "⚙️", title: "إعدادات", en: "SETTINGS")
                    }
                    NavigationLink { SearchView() } label: {
                        GlassCard(icon: "🔍", title: "بحث", en: "SEARCH")
                    }
                }
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.bottom, 28)
            }
            .background(Bg())
            .navigationBarHidden(true)
        }
    }
}

let sectionNames = ["القنوات", "أفلام", "مسلسلات"]

struct CategoriesView: View {
    @EnvironmentObject var api: API
    let type: Int
    @State private var cats: [Category] = []
    @State private var error: String?
    @State private var loading = true
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                NavigationLink { ItemsView(type: type, title: "⭐ المفضلة", categoryId: nil, favoritesOnly: true) } label: {
                    GlassCard(icon: "⭐", title: "المفضلة", en: "FAVORITES · \(api.favs(type).count)")
                }
                ForEach(cats) { c in
                    NavigationLink { ItemsView(type: type, title: c.name, categoryId: c.id, favoritesOnly: false) } label: {
                        GlassCard(icon: "🗂️", title: c.name)
                    }
                }
                if loading { ProgressView().tint(gold).padding() }
                if let error { Text(error).foregroundColor(.red.opacity(0.9)).padding() }
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.vertical, 16)
        }
        .background(Bg())
        .navigationTitle(sectionNames[type])
        .task {
            do { cats = try await api.categories(type) }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

struct ItemCell: View {
    @EnvironmentObject var api: API
    let type: Int; let item: Item
    @State private var fav = false
    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 0) {
                AsyncImage(url: URL(string: item.icon)) { img in
                    img.resizable().scaledToFill()
                } placeholder: { Color(red: 0.08, green: 0.07, blue: 0.06) }
                .frame(height: type == 0 ? 84 : 150).clipped()
                Text(item.name).font(.system(size: 13)).lineLimit(2)
                    .frame(minHeight: 40, alignment: .topLeading).padding(8)
                    .foregroundColor(Color(red: 0.96, green: 0.92, blue: 0.82))
            }
            Button(fav ? "★" : "☆") { fav = api.toggleFav(type, item) }
                .font(.system(size: 18)).foregroundColor(Color(red: 1, green: 0.85, blue: 0.47))
                .frame(width: 34, height: 34).background(Color.black.opacity(0.55)).clipShape(Circle())
                .padding(6)
        }
        .background(Color.black.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.45)))
        .onAppear { fav = api.isFav(type, item) }
    }
}

struct ItemsView: View {
    @EnvironmentObject var api: API
    let type: Int; let title: String; let categoryId: String?; let favoritesOnly: Bool
    @State private var items: [Item] = []
    @State private var error: String?
    @State private var loading = true
    @State private var play: PlayRequest?
    var body: some View {
        ScrollView {
            if loading { ProgressView().tint(gold).padding(.top, 60) }
            else if let error { Text(error).foregroundColor(.red.opacity(0.9)).padding() }
            else if items.isEmpty { Text("لا يوجد محتوى هنا").padding(.top, 60) }
            else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                    ForEach(items.prefix(2000)) { item in
                        if type == 0 {
                            Button {
                                if let url = api.playURL(0, item) {
                                    play = PlayRequest(url: url, title: item.name, live: true)
                                }
                            } label: { ItemCell(type: type, item: item) }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink { DetailsView(type: type, item: item) }
                                label: { ItemCell(type: type, item: item) }
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(Bg())
        .navigationTitle(title)
        .playerCover($play)
        .task {
            if favoritesOnly { items = api.favs(type); loading = false; return }
            do { items = try await api.streams(type, categoryId: categoryId) }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

struct DetailsView: View {
    @EnvironmentObject var api: API
    let type: Int; let item: Item
    @State private var info: [String: String] = [:]
    @State private var episodes: [String: [Item]] = [:]
    @State private var plot = ""
    @State private var translated: String?
    @State private var showOriginal = false
    @State private var fav = false
    @State private var play: PlayRequest?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    AsyncImage(url: URL(string: info["cover_big"] ?? info["movie_image"] ?? item.icon)) { img in
                        img.resizable().scaledToFill()
                    } placeholder: { Color.black.opacity(0.5) }
                    .frame(width: 150, height: 220).clipped().cornerRadius(18)
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(gold.opacity(0.6)))
                    VStack(alignment: .leading, spacing: 8) {
                        metaRow("السنة", info["releaseDate"] ?? info["releasedate"] ?? info["year"])
                        metaRow("التقييم", info["rating"])
                        metaRow("المدة", info["duration"])
                        metaRow("النوع", info["genre"])
                        metaRow("إخراج", info["director"])
                        metaRow("طاقم", info["cast"])
                    }
                }
                HStack(spacing: 10) {
                    if type == 1, let url = api.playURL(1, item) {
                        Button { play = PlayRequest(url: url, title: item.name, live: false) } label: {
                            Text("▶ تشغيل").font(.headline).frame(maxWidth: .infinity).padding()
                                .background(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.47),
                                                                     Color(red: 0.85, green: 0.6, blue: 0.12)],
                                                           startPoint: .top, endPoint: .bottom))
                                .foregroundColor(Color(red: 0.14, green: 0.09, blue: 0.01)).cornerRadius(16)
                        }
                    }
                    Button(fav ? "★ مفضلة" : "☆ مفضلة") { fav = api.toggleFav(type, item) }
                        .padding().background(Color.black.opacity(0.55)).cornerRadius(16)
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.7)))
                        .foregroundColor(.white)
                }
                if !plot.isEmpty {
                    Text(showOriginal ? plot : (translated ?? plot))
                        .lineSpacing(6).padding(16)
                        .background(Color.black.opacity(0.55)).cornerRadius(18)
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(gold.opacity(0.35)))
                    if translated != nil {
                        Button(showOriginal ? "إظهار الترجمة" : "إظهار النص الأصلي") { showOriginal.toggle() }
                            .foregroundColor(gold)
                    }
                }
                ForEach(episodes.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }, id: \.self) { season in
                    Text("الموسم \(season)").font(.headline).foregroundColor(gold)
                    ForEach(episodes[season] ?? []) { ep in
                        if let url = api.playURL(2, ep) {
                            Button { play = PlayRequest(url: url, title: ep.name, live: false) } label: {
                                GlassCard(icon: "▶", title: ep.f["title"] ?? ep.name)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Bg())
        .navigationTitle(item.name)
        .playerCover($play)
        .onAppear { fav = api.isFav(type, item) }
        .task { await load() }
    }
    @ViewBuilder func metaRow(_ k: String, _ v: String?) -> some View {
        if let v, !v.isEmpty, v != "null" {
            Text("\(k): \(v)").font(.system(size: 15)).foregroundColor(Color(red: 0.85, green: 0.78, blue: 0.6))
        }
    }
    func load() async {
        let id = type == 2 ? (item.f["series_id"] ?? "") : (item.f["stream_id"] ?? "")
        guard let r = try? await api.info(type, id: id) else { return }
        if let inf = r["info"] as? [String: Any] {
            info = Item(inf).f
            plot = info["plot"] ?? info["description"] ?? ""
        }
        if type == 2, let eps = r["episodes"] as? [String: Any] {
            var out: [String: [Item]] = [:]
            for (season, list) in eps {
                out[season] = (list as? [[String: Any]] ?? []).map(Item.init)
            }
            episodes = out
        }
        if !plot.isEmpty {
            translated = await Translator.toArabic(plot)
        }
    }
}

struct SearchView: View {
    @EnvironmentObject var api: API
    @State private var query = ""
    @State private var catalogs: [[Item]] = [[], [], []]
    @State private var loaded = [false, false, false]
    @State private var play: PlayRequest?
    func norm(_ s: String) -> String {
        var v = s.lowercased()
        for (a, b) in [("إ", "ا"), ("أ", "ا"), ("آ", "ا"), ("ة", "ه"), ("ى", "ي"), ("ـ", "")] {
            v = v.replacingOccurrences(of: a, with: b)
        }
        return v
    }
    func hits(_ t: Int) -> [Item] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        return Array(catalogs[t].filter { norm($0.name).contains(q) }.prefix(60))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TextField("ابحث في القنوات والأفلام والمسلسلات…", text: $query)
                    .padding().background(Color.black.opacity(0.62)).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.6)))
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("اكتب حرفًا واحدًا وستظهر النتائج مباشرة").foregroundColor(gold.opacity(0.85))
                } else {
                    ForEach(0..<3, id: \.self) { t in
                        if !hits(t).isEmpty {
                            Text("\(["📺", "🎬", "📼"][t]) \(sectionNames[t])")
                                .font(.headline).foregroundColor(gold)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                                ForEach(hits(t)) { item in
                                    if t == 0 {
                                        Button {
                                            if let url = api.playURL(0, item) {
                                                play = PlayRequest(url: url, title: item.name, live: true)
                                            }
                                        } label: { ItemCell(type: t, item: item) }
                                        .buttonStyle(.plain)
                                    } else {
                                        NavigationLink { DetailsView(type: t, item: item) }
                                            label: { ItemCell(type: t, item: item) }
                                    }
                                }
                            }
                        }
                    }
                    if loaded.allSatisfy({ $0 }) && (0..<3).allSatisfy({ hits($0).isEmpty }) {
                        Text("لا نتائج")
                    }
                }
            }
            .padding(16)
        }
        .background(Bg())
        .navigationTitle("بحث")
        .playerCover($play)
        .task {
            for t in 0..<3 {
                catalogs[t] = (try? await api.streams(t, categoryId: nil)) ?? []
                loaded[t] = true
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var api: API
    @State private var server = ""
    @State private var msg: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("المستخدم: \(api.user)")
                    Text("السيرفر: \(api.server)")
                    if let exp = api.account["exp_date"], let ts = Double(exp) {
                        Text("الانتهاء: \(Date(timeIntervalSince1970: ts).formatted(date: .abbreviated, time: .omitted))")
                    }
                    Text("الحالة: \(api.account["status"] ?? "—")")
                    Text("الاتصالات القصوى: \(api.account["max_connections"] ?? "—")")
                }
                .padding(16).background(Color.black.opacity(0.55)).cornerRadius(18)
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(gold.opacity(0.35)))
                Text("إعدادات السيرفر").font(.headline).foregroundColor(gold)
                TextField("السيرفر", text: $server)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding().background(Color.black.opacity(0.62)).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.6)))
                Button("حفظ السيرفر والتحقق") {
                    Task {
                        let old = api.server
                        api.server = API.normServer(server)
                        msg = "جاري التحقق…"
                        do { try await api.auth(); api.save(); msg = "تم الحفظ ✓" }
                        catch { api.server = old; msg = "فشل التحقق، رجع السيرفر السابق: \(error.localizedDescription)" }
                    }
                }
                .frame(maxWidth: .infinity).padding()
                .background(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.47),
                                                     Color(red: 0.85, green: 0.6, blue: 0.12)],
                                           startPoint: .top, endPoint: .bottom))
                .foregroundColor(Color(red: 0.14, green: 0.09, blue: 0.01)).cornerRadius(16)
                if let msg { Text(msg).foregroundColor(gold) }
                Button("تسجيل الخروج") { api.logout() }
                    .padding().background(Color.black.opacity(0.55)).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(gold.opacity(0.7)))
                    .foregroundColor(.white)
            }
            .padding(16)
        }
        .background(Bg())
        .navigationTitle("إعدادات")
        .onAppear { server = api.server }
    }
}
