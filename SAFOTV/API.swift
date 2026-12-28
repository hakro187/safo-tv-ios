import Foundation
import Combine

struct Item: Identifiable, Codable, Hashable {
    var f: [String: String]
    var id: String { (f["stream_id"] ?? f["series_id"] ?? f["id"] ?? f["name"] ?? "item") + "|" + (f["name"] ?? f["title"] ?? "") }
    var name: String { f["name"] ?? f["title"] ?? "" }
    var icon: String { let i = f["stream_icon"] ?? ""; return i.isEmpty ? (f["cover"] ?? "") : i }
    init(_ dict: [String: Any]) {
        var out: [String: String] = [:]
        for (k, v) in dict {
            if let s = v as? String { out[k] = s }
            else if let n = v as? NSNumber { out[k] = n.stringValue }
            else if !(v is NSNull) { out[k] = "\(v)" }
        }
        f = out
    }
    init(f: [String: String]) { self.f = f }
}

struct Category: Identifiable, Hashable {
    var id: String; var name: String
}

/// IPTV hosts (e.g. a workers.dev front) 307-redirect https requests to a
/// plain-http backend. If ATS were enforced (signer stripping Info.plist
/// keys), following that downgrade redirect fails with -1022. Upgrade such
/// downgrade redirects back to https; the backend serves the same API over
/// TLS (verified). Redirects of originally-http requests are left alone so
/// http-only servers keep working with ATS off.
final class RedirectUpgradeDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard task.originalRequest?.url?.scheme == "https",
              let url = request.url, url.scheme == "http",
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            completionHandler(request); return
        }
        c.scheme = "https"
        guard let secure = c.url else { completionHandler(request); return }
        var upgraded = request
        upgraded.url = secure
        completionHandler(upgraded)
    }
}

@MainActor
final class API: ObservableObject {
    private static let redirectDelegate = RedirectUpgradeDelegate()
    static let session = URLSession(configuration: .default,
                                    delegate: redirectDelegate,
                                    delegateQueue: nil)
    static let shared = API()
    @Published var server: String
    @Published var user: String
    @Published var pass: String
    @Published var loggedIn = false
    @Published var account: [String: String] = [:]

    private init() {
        let d = UserDefaults.standard
        server = d.string(forKey: "server") ?? ""
        user = d.string(forKey: "user") ?? ""
        pass = d.string(forKey: "pass") ?? ""
    }

    func save() {
        let d = UserDefaults.standard
        d.set(server, forKey: "server"); d.set(user, forKey: "user"); d.set(pass, forKey: "pass")
    }
    func logout() {
        user = ""; pass = ""; loggedIn = false
        let d = UserDefaults.standard
        d.removeObject(forKey: "user"); d.removeObject(forKey: "pass")
        d.set(server, forKey: "server")
    }
    static func normServer(_ s: String) -> String {
        var v = s.trimmingCharacters(in: .whitespaces)
        if !v.hasPrefix("http://") && !v.hasPrefix("https://") { v = "http://" + v }
        while v.hasSuffix("/") { v.removeLast() }
        // Cloudflare Workers hosts always support HTTPS; using it avoids ATS
        // blocking the login/stream requests even if a signer strips ATS keys.
        if v.hasPrefix("http://"), let host = URL(string: v)?.host,
           host.hasSuffix(".workers.dev") {
            v = "https://" + v.dropFirst("http://".count)
        }
        return v
    }
    private func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
    func apiURL(_ action: String?, _ extra: String = "") -> URL? {
        var u = "\(server)/player_api.php?username=\(enc(user))&password=\(enc(pass))"
        if let action { u += "&action=\(action)" }
        u += extra
        return URL(string: u)
    }
    func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("IPTVSmartersPlayer", forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 60
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await API.session.data(for: req)
        } catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection {
            // ATS blocked plain HTTP (e.g. signer stripped ATS keys): retry over HTTPS.
            guard url.scheme == "http",
                  var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw e }
            c.scheme = "https"
            guard let secure = c.url else { throw e }
            req.url = secure
            (data, resp) = try await API.session.data(for: req)
        }
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
            throw NSError(domain: "SAFO", code: h.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(h.statusCode)"])
        }
        return data
    }
    func json(_ action: String?, _ extra: String = "") async throws -> Any {
        guard let url = apiURL(action, extra) else { throw URLError(.badURL) }
        return try JSONSerialization.jsonObject(with: try await get(url))
    }
    func auth() async throws {
        let o = try await json(nil) as? [String: Any]
        let ui = o?["user_info"] as? [String: Any]
        let authVal = (ui?["auth"] as? NSNumber)?.intValue ?? Int(ui?["auth"] as? String ?? "") ?? 0
        guard authVal == 1 else {
            throw NSError(domain: "SAFO", code: 401,
                          userInfo: [NSLocalizedDescriptionKey: "بيانات الدخول غير صحيحة"])
        }
        var acc: [String: String] = [:]
        ui?.forEach { k, v in acc[k] = (v as? NSNumber)?.stringValue ?? "\(v)" }
        account = acc
        loggedIn = true
    }
    func categories(_ type: Int) async throws -> [Category] {
        let actions = ["get_live_categories", "get_vod_categories", "get_series_categories"]
        let arr = try await json(actions[type]) as? [[String: Any]] ?? []
        return arr.map { Category(id: "\($0["category_id"] ?? "")", name: "\($0["category_name"] ?? "")") }
    }
    func streams(_ type: Int, categoryId: String?) async throws -> [Item] {
        let actions = ["get_live_streams", "get_vod_streams", "get_series"]
        var extra = ""
        if let categoryId { extra = "&category_id=\(enc(categoryId))" }
        let arr = try await json(actions[type], extra) as? [[String: Any]] ?? []
        return arr.map(Item.init)
    }
    func info(_ type: Int, id: String) async throws -> [String: Any] {
        if type == 2 {
            return try await json("get_series_info", "&series_id=\(enc(id))") as? [String: Any] ?? [:]
        }
        return try await json("get_vod_info", "&vod_id=\(enc(id))") as? [String: Any] ?? [:]
    }
    static func cleanId(_ s: String?) -> String {
        let v = (s ?? "").trimmingCharacters(in: .whitespaces)
        return v.lowercased() == "null" ? "" : v
    }
    static func cleanExt(_ s: String?) -> String {
        var v = (s ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        while v.hasPrefix(".") { v.removeFirst() }
        return (v.isEmpty || v == "null") ? "mp4" : v
    }
    /// Live URL is raw MPEG-TS .ts for the VLC engine. The hybrid player
    /// first tries Apple's AVPlayerViewController on the .m3u8 rendition
    /// and falls back to VLC/.ts if AVPlayer fails or is audio-only.
    func playURL(_ type: Int, _ o: Item) -> URL? {
        let u = enc(user), p = enc(pass)
        switch type {
        case 0: return URL(string: "\(server)/live/\(u)/\(p)/\(API.cleanId(o.f["stream_id"])).ts")
        case 1: return URL(string: "\(server)/movie/\(u)/\(p)/\(API.cleanId(o.f["stream_id"])).\(API.cleanExt(o.f["container_extension"]))")
        default: return URL(string: "\(server)/series/\(u)/\(p)/\(API.cleanId(o.f["id"])).\(API.cleanExt(o.f["container_extension"]))")
        }
    }
    func mask(_ url: URL) -> String {
        var m = url.absoluteString
        for v in [user, pass] where !v.isEmpty {
            m = m.replacingOccurrences(of: "/\(enc(v))/", with: "/***/")
                 .replacingOccurrences(of: "/\(v)/", with: "/***/")
        }
        return m
    }
    // Favorites, per section, persisted as JSON.
    func favs(_ type: Int) -> [Item] {
        guard let data = UserDefaults.standard.data(forKey: "fav\(type)"),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items
    }
    func isFav(_ type: Int, _ o: Item) -> Bool { favs(type).contains { $0.id == o.id } }
    @discardableResult
    func toggleFav(_ type: Int, _ o: Item) -> Bool {
        var f = favs(type)
        if let i = f.firstIndex(where: { $0.id == o.id }) { f.remove(at: i) } else { f.insert(o, at: 0) }
        if let data = try? JSONEncoder().encode(f) {
            UserDefaults.standard.set(data, forKey: "fav\(type)")
        }
        objectWillChange.send()
        return isFav(type, o)
    }
}
