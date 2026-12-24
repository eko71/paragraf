import Foundation
import PDFKit
import ZIPFoundation

struct ImportJob: Codable {
    var book: String
    var chunks: [String]
    var keyChunks: [String]
    var next = 0
    var nextKey = 0
    var keys: [String: String] = [:]
}

struct Flex: Decodable {
    var s: String
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let x = try? c.decode(String.self) { s = x }
        else if let n = try? c.decode(Int.self) { s = String(n) }
        else { s = "" }
    }
}

struct RawQ: Decodable {
    var test: Flex?
    var no: Flex?
    var group: Flex?
    var passage: String?
    var stem: String?
    var options: [String]?
    var answer: Flex?
    var topic: String?
    var image: String?
}

extension String {
    func count(of pattern: String) -> Int {
        (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: self, range: NSRange(startIndex..., in: self)) ?? 0
    }
}

final class Importer: ObservableObject {
    @Published var status = "Hazır"
    @Published var running = false
    @Published var progress = 0.0
    @Published var found = 0
    @Published var job: ImportJob?
    private var task: Task<Void, Never>?
    private var store: Store?
    private let jobURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(AppConfig.id)_importjob.json")

    @MainActor func attach(_ s: Store) {
        guard store == nil else { return }
        store = s
        if let d = try? Data(contentsOf: jobURL), let j = try? JSONDecoder().decode(ImportJob.self, from: d) {
            job = j
            status = "Yarım kalan tarama var: Devam et'e bas"
            update()
        }
    }

    // MARK: Dosyadan metin çıkarma
    static func pages(of url: URL) throws -> [String] {
        if url.pathExtension.lowercased() == "pdf" {
            guard let d = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
            return (0..<d.pageCount).map { d.page(at: $0)?.string ?? "" }
        }
        guard let ar = Archive(url: url, accessMode: .read), let e = ar["word/document.xml"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var data = Data()
        _ = try ar.extract(e) { data.append($0) }
        var s = String(decoding: data, as: UTF8.self)
        s = s.replacingOccurrences(of: "</w:p>", with: "\n")
            .replacingOccurrences(of: "<w:tab/>", with: " ")
            .replacingOccurrences(of: "<w:br/>", with: "\n")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var pages: [String] = []
        var cur = ""
        for l in s.components(separatedBy: "\n") {
            cur += l + "\n"
            if cur.count > 3000 { pages.append(cur); cur = "" }
        }
        if !cur.isEmpty { pages.append(cur) }
        return pages
    }

    static func chunk(_ pages: [String], limit: Int = 9000) -> [String] {
        var out: [String] = []
        var cur = ""
        for p in pages {
            if cur.count + p.count > limit && !cur.isEmpty {
                out.append(cur)
                cur = String(cur.suffix(1200)) + "\n"   // sayfa sınırında kesilen soru için örtüşme
            }
            cur += p + "\n"
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func cleanName(_ n: String) -> String {
        n.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").joined(separator: " ")
    }

    @MainActor func prepare(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "json" {   // hazır soru dosyası: Gemini kullanılmaz
            guard let st = store, let t = try? String(contentsOf: url, encoding: .utf8) else { status = "Dosya okunamadı"; return }
            let before = st.db.questions.count
            addQuestions(t, book: Self.cleanName(url.deletingPathExtension().lastPathComponent))
            status = "\(st.db.questions.count - before) soru eklendi"
            return
        }
        guard let pages = try? Self.pages(of: url) else { status = "Dosya okunamadı"; return }
        var q: [String] = [], k: [String] = []
        var empty = 0
        for p in pages {
            if p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { empty += 1; continue }
            let opts = p.count(of: #"(?m)^\s*\(?[A-E]\s*[\)\.]"#)
            let keyish = p.count(of: #"\b\d{1,3}\s*[-–.:)]?\s*[A-E]\b"#)
            if opts >= 2 { q.append(p) } else if keyish >= 8 { k.append(p) }
        }
        let name = Self.cleanName(url.deletingPathExtension().lastPathComponent)
        job = ImportJob(book: name, chunks: Self.chunk(q), keyChunks: Self.chunk(k))
        save()
        status = "\(name): \(job!.chunks.count) soru parçası, \(job!.keyChunks.count) anahtar parçası" + (empty > 0 ? " · \(empty) boş (taranmış) sayfa atlandı" : "")
    }

    @MainActor func start() {
        guard task == nil, job != nil else { return }
        running = true
        task = Task { @MainActor in
            await self.run()
            self.running = false
            self.task = nil
        }
    }
    @MainActor func pause() { task?.cancel(); status = "Duraklatıldı" }
    @MainActor func discard() {
        task?.cancel(); job = nil; progress = 0; status = "Hazır"
        try? FileManager.default.removeItem(at: jobURL)
    }

    private func save() {
        if let j = job, let d = try? JSONEncoder().encode(j) { try? d.write(to: jobURL, options: .atomic) }
        store?.save()
    }
    @MainActor private func update() {
        guard let j = job else { return }
        progress = Double(j.next + j.nextKey) / Double(max(1, j.chunks.count + j.keyChunks.count))
        found = store?.db.questions.filter { $0.source == j.book }.count ?? 0
    }

    // MARK: Tarama döngüsü (limit dolunca yedek modele geçer, bekler, kaldığı yerden sürer)
    @MainActor private func run() async {
        let key = Keychain.get()
        guard !key.isEmpty else { status = "Önce Gemini anahtarını kaydet"; return }
        var models: [String]
        do { models = try await Gemini.models(key: key) } catch { status = "Modeller alınamadı: anahtarı ve interneti kontrol et"; return }
        guard !models.isEmpty else { status = "Uygun Gemini modeli bulunamadı"; return }
        var mi = 0, fails = 0, waits = 0
        while !Task.isCancelled {
            guard let j = job, j.next < j.chunks.count || j.nextKey < j.keyChunks.count else { break }
            let isKey = j.next >= j.chunks.count
            let text = isKey ? j.keyChunks[j.nextKey] : j.chunks[j.next]
            status = "Taranıyor (\(models[mi])) · \(isKey ? "cevap anahtarı" : "sorular")"
            do {
                let out = try await Gemini.generate(model: models[mi], key: key, prompt: isKey ? Self.keyPrompt(text) : Self.qPrompt(text))
                if isKey { absorbKeys(out); job?.nextKey += 1 } else { addQuestions(out, book: j.book); job?.next += 1 }
                fails = 0; waits = 0
                save(); update()
                try? await Task.sleep(nanoseconds: 6_000_000_000)
            } catch let e as GeminiError where e.rate {
                if mi + 1 < models.count { mi += 1; continue }
                mi = 0; waits += 1
                if waits > 3 { status = "Limit doldu (günlük olabilir). Daha sonra Devam et'e bas"; return }
                for s in stride(from: 65, to: 0, by: -1) {
                    if Task.isCancelled { return }
                    status = "Limit doldu · \(s) sn bekleniyor"
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            } catch {
                fails += 1
                if fails >= 3 { status = "Hata oluştu. Devam et'e basıp tekrar dene"; return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        if let j = job, j.next >= j.chunks.count, j.nextKey >= j.keyChunks.count { finish() }
        else if Task.isCancelled { status = "Duraklatıldı" }
    }

    @MainActor private func finish() {
        applyKeys()
        update()
        let b = job?.book ?? ""
        let all = store?.db.questions.filter { $0.source == b } ?? []
        let pend = all.filter { $0.answer == nil }.count
        let unk = all.filter { $0.topic == "Belirsiz" }.count
        status = "Bitti: \(all.count) soru · \(pend) cevapsız · \(unk) belirsiz konu (Kaynaklar'dan düzelt)"
        job = nil; progress = 1
        try? FileManager.default.removeItem(at: jobURL)
        store?.save()
    }

    // MARK: Ayrıştırma
    static func json(_ s: String) -> Data {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "[") { t = String(t[a...]) }
        if let b = t.lastIndex(of: "]") { t = String(t[...b]) }
        else if let r = t.range(of: "}", options: .backwards) { t = String(t[..<r.upperBound]) + "]" }
        return Data(t.utf8)
    }
    static func sig(_ stem: String, _ opts: [String], _ passage: String?) -> String {
        String((stem + opts.joined()).lowercased().filter { $0.isLetter || $0.isNumber }.prefix(220))
            + String((passage ?? "").lowercased().filter { $0.isLetter || $0.isNumber }.prefix(120))
    }
    static func idx(_ a: String?) -> Int? {
        guard let c = a?.trimmingCharacters(in: .whitespaces).uppercased().first else { return nil }
        return ["A", "B", "C", "D", "E"].firstIndex(of: String(c))
    }
    static func norm(_ t: String) -> String {
        t.lowercased().filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of: "0+(\\d)", with: "$1", options: .regularExpression)
    }

    @MainActor private func addQuestions(_ out: String, book: String) {
        guard let st = store, let items = try? JSONDecoder().decode([RawQ].self, from: Self.json(out)) else { return }
        var existing = Set(st.db.questions.map { Self.sig($0.stem, $0.options, $0.passage) })
        for r in items {
            guard let stem = r.stem, let opts = r.options, opts.count >= 4, opts.count <= 5, !stem.isEmpty else { continue }
            let sig = Self.sig(stem, opts, r.passage?.trimmingCharacters(in: .whitespacesAndNewlines))
            let ans = Self.idx(r.answer?.s)
            if existing.contains(sig) {   // aynı soru ikinci kez gelirse kopya eklenmez, cevap boşsa doldurulur
                if let a = ans, a < opts.count,
                   let i = st.db.questions.firstIndex(where: { Self.sig($0.stem, $0.options, $0.passage) == sig && $0.answer == nil }) {
                    st.db.questions[i].answer = a
                }
                continue
            }
            existing.insert(sig)
            let topic = AppConfig.scanTopics.contains(r.topic ?? "") ? r.topic! : "Belirsiz"
            let g = (r.group?.s ?? "").isEmpty ? nil : "\(book)|\(r.group!.s)"
            let p = (r.passage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            st.db.questions.append(Question(
                id: stableHash(book + sig), source: book, topic: topic, group: g,
                passage: p.isEmpty ? nil : p, stem: stem, options: opts,
                answer: (ans != nil && ans! < opts.count) ? ans : nil,
                test: r.test?.s, no: Int(r.no?.s ?? "")))
            st.db.questions[st.db.questions.count - 1].image = r.image.map { QImage.store($0, id: stableHash(book + sig)) }
        }
        st.save()
    }

    @MainActor private func absorbKeys(_ out: String) {
        guard let items = try? JSONDecoder().decode([RawQ].self, from: Self.json(out)) else { return }
        for r in items {
            guard let a = r.answer?.s, let n = Int(r.no?.s ?? "") else { continue }
            job?.keys[Self.norm(r.test?.s ?? "") + "|" + String(n)] = a
        }
        applyKeys()
    }

    /// Cevap anahtarını "test etiketi + soru no" ile eşleştirir. Eşleşmeyen veya geçersiz cevap kaydedilmez (soru havuza girmez).
    @MainActor private func applyKeys() {
        guard let st = store, let j = job else { return }
        for i in st.db.questions.indices where st.db.questions[i].source == j.book && st.db.questions[i].answer == nil {
            let q = st.db.questions[i]
            guard let n = q.no else { continue }
            let a = j.keys[Self.norm(q.test ?? "") + "|" + String(n)] ?? j.keys["|" + String(n)]
            if let idx = Self.idx(a), idx < q.options.count { st.db.questions[i].answer = idx }
        }
        st.save()
    }

    // MARK: Gemini komutları
    static func qPrompt(_ text: String) -> String {
        """
        Sen bir \(AppConfig.examName) \(AppConfig.subject) sorusu ayıklama asistanısın. Aşağıdaki metindeki sınav sorularını OLDUĞU GİBİ çıkar. Soruyu çözme, cevabı tahmin etme.
        KURALLAR:
        - Metni, noktalamayı ve şıkları aynen kopyala. Filigran, sayfa numarası, reklam, kapak ve açıklama bilgilerini alma.
        - Yalnızca soru kökü ve şıkları tam olan soruları ver, yarım kalanı atla.
        - "test": sorunun ait olduğu test/deneme başlığı (örn "Test 3"), bilinmiyorsa "".
        - "no": sorunun numarası (sayı).
        - Ortak metne bağlı birden fazla soru varsa her soruya aynı "group" değerini ver ve ortak metni "passage" alanına yaz.
        - "options": 5 şık, başındaki "A)" gibi harfler OLMADAN.
        - "answer": cevap metinde açıkça yazıyorsa harf (A-E), yoksa null.
        - "topic": tam olarak şunlardan biri, hiçbiri uymazsa "Belirsiz": \(AppConfig.scanTopics.joined(separator: " | ")). Konuyu paragraftan değil soru kökünden belirle.
        \(AppConfig.stemRule)
        ÇIKTI: yalnızca JSON dizi: [{"test":"","no":1,"group":null,"passage":"","stem":"","options":["","","","",""],"answer":null,"topic":""}]
        METİN:
        \(text)
        """
    }
    static func keyPrompt(_ text: String) -> String {
        """
        Aşağıdaki metin bir cevap anahtarıdır. Test/deneme başlığına göre her cevabı çıkar. Görünmeyen cevabı yazma, tahmin etme.
        ÇIKTI: yalnızca JSON dizi: [{"test":"Test 1","no":1,"answer":"D"}]
        METİN:
        \(text)
        """
    }
}
