import Foundation
import Security

enum Keychain {
    static func set(_ v: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: "gemini_\(AppConfig.id)"]
        SecItemDelete(q as CFDictionary)
        var a = q
        a[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(a as CFDictionary, nil)
    }
    static func get() -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: "gemini_\(AppConfig.id)",
                                kSecReturnData as String: true]
        var r: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data {
            return String(decoding: d, as: UTF8.self)
        }
        return ""
    }
}

struct GeminiError: Error { var msg: String; var rate = false }

enum Gemini {
    static let base = "https://generativelanguage.googleapis.com/v1beta"

    /// Anahtar yapıştırılınca çağrılır: metin üretebilen Gemini modellerini bulup en uygun sıraya dizer.
    static func models(key: String) async throws -> [String] {
        guard let url = URL(string: "\(base)/models?pageSize=200&key=\(key)") else { throw GeminiError(msg: "Anahtar geçersiz") }
        let (d, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw GeminiError(msg: "Anahtar geçersiz veya erişim yok") }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        let arr = j?["models"] as? [[String: Any]] ?? []
        var names: [String] = []
        for m in arr {
            guard let n = m["name"] as? String,
                  let meth = m["supportedGenerationMethods"] as? [String],
                  meth.contains("generateContent") else { continue }
            let l = n.lowercased()
            guard l.contains("gemini"), l.contains("flash") else { continue }
            if ["image", "tts", "live", "audio", "embed", "vision", "robotics", "computer"].contains(where: { l.contains($0) }) { continue }
            names.append(l.replacingOccurrences(of: "models/", with: ""))
        }
        func score(_ n: String) -> Double {
            var s = 0.0
            if let r = n.range(of: #"gemini-(\d+(\.\d+)?)"#, options: .regularExpression) {
                s += Double(n[r].dropFirst(7)) ?? 0
            }
            if n.contains("preview") || n.contains("exp") { s -= 0.5 }
            if n.contains("lite") { s -= 0.3 }
            return s
        }
        return names.sorted { score($0) > score($1) }
    }

    static func generate(model: String, key: String, prompt: String) async throws -> String {
        guard let url = URL(string: "\(base)/models/\(model):generateContent?key=\(key)") else { throw GeminiError(msg: "Adres hatası") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 240
        let body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["temperature": 0, "responseMimeType": "application/json"]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { throw GeminiError(msg: "Limit doldu", rate: true) }
        guard code == 200 else { throw GeminiError(msg: "Hata \(code)") }
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        let cand = (j?["candidates"] as? [[String: Any]])?.first
        let parts = (cand?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
        return parts?.first?["text"] as? String ?? ""
    }
}
