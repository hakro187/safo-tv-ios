import Foundation
import CryptoKit

/// Automatic professional Arabic translation: Google Translate free endpoint
/// (best free quality), MyMemory fallback, cached locally. No API keys.
enum Translator {
    static func isArabic(_ s: String) -> Bool {
        var ar = 0, letters = 0
        for c in s where c.isLetter {
            letters += 1
            if let v = c.unicodeScalars.first, (0x0600...0x06FF).contains(Int(v.value)) { ar += 1 }
        }
        return letters > 0 && ar * 2 > letters
    }
    private static func qualityOK(_ src: String, _ out: String?) -> Bool {
        guard let out, !out.trimmingCharacters(in: .whitespaces).isEmpty,
              out.lowercased() != src.lowercased(), isArabic(out) else { return false }
        let r = Double(out.count) / Double(max(1, src.count))
        return r > 0.25 && r < 3.5
    }
    private static func chunks(_ text: String, _ max: Int) -> [String] {
        var out: [String] = [], cur = ""
        for part in text.components(separatedBy: ". ") {
            if !cur.isEmpty && cur.count + part.count > max { out.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : ". ") + part
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
    private static func get(_ url: String) async throws -> Data {
        var req = URLRequest(url: URL(string: url)!)
        req.setValue("Mozilla/5.0 (iPhone) SAFO-TV", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let (d, r) = try await URLSession.shared.data(for: req)
        if let h = r as? HTTPURLResponse, h.statusCode != 200 { throw URLError(.badServerResponse) }
        return d
    }
    private static func google(_ q: String) async throws -> String {
        let e = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? q
        let d = try await get("https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=ar&dt=t&q=\(e)")
        let root = try JSONSerialization.jsonObject(with: d) as? [Any]
        let segs = root?.first as? [[Any]] ?? []
        return segs.compactMap { $0.first as? String }.joined()
    }
    private static func myMemory(_ q: String) async throws -> String {
        let e = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~|"))) ?? q
        let d = try await get("https://api.mymemory.translated.net/get?langpair=autodetect|ar&q=\(e)")
        let o = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        let t = (o?["responseData"] as? [String: Any])?["translatedText"] as? String ?? ""
        return t.replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
    }
    static func toArabic(_ text: String) async -> String? {
        if isArabic(text) { return nil }
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        let key = "tr_\(digest)"
        if let cached = UserDefaults.standard.string(forKey: key) { return cached }
        for engine in [0, 1] {
            do {
                var parts: [String] = []
                for ch in chunks(text, engine == 0 ? 850 : 430) {
                    parts.append(engine == 0 ? try await google(ch) : try await myMemory(ch))
                }
                let out = parts.joined(separator: " ")
                if qualityOK(text, out) {
                    UserDefaults.standard.set(out, forKey: key)
                    return out
                }
            } catch { continue }
        }
        return nil
    }
}
