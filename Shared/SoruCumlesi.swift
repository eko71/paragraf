import SwiftUI

extension Reading {
    /// Geri sayımda gösterilecek soru cümlesi. Ayrı yazılmış olabilir, paragrafın
    /// sonunda olabilir veya başı paragrafta, devamı soru alanında kalmış olabilir.
    static func prompt(_ q: Question) -> String {
        let stem = q.stem.trimmingCharacters(in: .whitespacesAndNewlines)
        let passage = (q.passage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // Soru cümlesi zaten ayrı ve tam yazılmışsa olduğu gibi göster.
        if !passage.isEmpty, stem.first?.isUppercase == true, stem.hasSuffix("?"), words(stem).count >= 5 { return stem }

        let full = passage.isEmpty ? stem : passage + " " + stem
        let parts = sentences(full)

        // "... seçeneği bulunuz." gibi yönerge metnin başında olabilir.
        if let order = parts.first(where: { $0.contains("bulunuz") }) { return order }

        // Sondaki "Bu parçada...", "Aşağıdakilerden..." ile başlayan yerden sona kadar al.
        let marker = #"Bu (parça|paragraf|metin|metn|diyalog|cümle|dizeler|iki )|Bu sözler|Yukarıda|Aşağıda|Verilen |Paragraf(ta|a göre|ın)"#
        if let re = try? NSRegularExpression(pattern: marker),
           let m = re.matches(in: full, range: NSRange(full.startIndex..., in: full)).last,
           let r = Range(m.range, in: full) {
            let tail = String(full[r.lowerBound...])
            if words(tail).count <= 80 { return tail }
        }

        // İşaret yoksa: son cümle; "Buna göre..." diye başlıyorsa son iki cümle.
        guard var last = parts.last else { return stem }
        if parts.count > 1, ["Buna göre", "Bu durumda", "Buradan", "Bu bilgi"].contains(where: { last.hasPrefix($0) }) {
            last = parts[parts.count - 2] + " " + last
        }
        return words(last).count >= 3 && words(last).count <= 80 ? last : stem
    }

    private static func sentences(_ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"[.!?…]["”’)]?\s+|\n+"#) else { return [s] }
        var out: [String] = []
        var start = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s) else { continue }
            out.append(String(s[start..<r.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines))
            start = r.upperBound
        }
        out.append(String(s[start...]).trimmingCharacters(in: .whitespacesAndNewlines))
        return out.filter { !$0.isEmpty }
    }
}

/// 3-2-1 sayılırken sayının altında duran soru cümlesi.
struct CountPrompt: View {
    let questions: [Question]
    let size: CGFloat
    var body: some View {
        ViewThatFits(in: .vertical) {
            texts
            ScrollView { texts }
        }
    }
    private var texts: some View {
        VStack(spacing: 10) {
            ForEach(questions) { q in
                Text(Reading.prompt(q)).font(.system(size: size, weight: .bold, design: Paper.design))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 24).frame(maxWidth: .infinity)
    }
}
