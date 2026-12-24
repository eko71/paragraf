import SwiftUI

enum Phase: Equatable { case count(Int), solving }
enum OptState { case idle, right, wrong }

struct FramePK: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct SourceBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.gray.opacity(0.12)))
    }
}

struct OptionRow: View {
    let letter: String
    let text: String
    let state: OptState
    let ripple: Bool
    let size: CGFloat
    private var tint: Color {
        switch state {
        case .right: return Color(red: 0.12, green: 0.48, blue: 0.26)
        case .wrong: return Color(red: 0.70, green: 0.13, blue: 0.17)
        case .idle: return ripple ? AppConfig.dark : .primary
        }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(letter))").bold().foregroundColor(tint)
            Text(text).foregroundColor(state == .idle ? .primary : tint)
            Spacer(minLength: 0)
            if state == .right { Text("✓").bold().foregroundColor(tint) }
            if state == .wrong { Text("✗").bold().foregroundColor(tint) }
        }
        .font(.system(size: size))
        .padding(.vertical, 12).padding(.horizontal, 8)
        .background(state == .right ? Color.green.opacity(0.12) : (state == .wrong ? Color.red.opacity(0.10) : Color.clear))
        .overlay(
            GeometryReader { g in
                Circle().fill(Color.red.opacity(0.2))
                    .frame(width: ripple ? g.size.width * 2.4 : 6, height: ripple ? g.size.width * 2.4 : 6)
                    .position(x: 22, y: g.size.height / 2)
                    .animation(.easeOut(duration: 0.6), value: ripple)
            }.clipped()
        )
        .overlay(Divider(), alignment: .bottom)
        .contentShape(Rectangle())
    }
}

struct NoteSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var text = ""
    var body: some View {
        NavigationStack {
            TextEditor(text: $text).padding()
                .navigationTitle("Not")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Kaydet") { store.mutate(id) { $0.note = text }; dismiss() } } }
        }
        .onAppear { text = store.q(id)?.note ?? "" }
    }
}

struct SolveView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("targetSecs") private var target = 60
    @AppStorage("haptic") private var haptic = true
    @AppStorage("pencilOnly") private var pencilOnly = true
    @AppStorage("leftW") private var leftW = 460.0
    @AppStorage("fontSize") private var fontSize = 17.0

    let pool: [Question]
    @State private var unit: [Question] = []
    @State private var seen = Set<String>()
    @State private var tried = Set<String>()
    @State private var deferred: [[Question]] = []
    @State private var sinceReview = 0
    @State private var phase: Phase = .count(3)
    @State private var paused = false
    @State private var chosen: [String: Int] = [:]
    @State private var skipped = Set<String>()
    @State private var pending: String? = nil
    @State private var qSecs = 0
    @State private var mark = 0
    @State private var good = 0
    @State private var bad = 0
    @State private var log: [Bool?] = []
    @State private var showList = false
    @State private var frames: [String: CGRect] = [:]
    @State private var clearTick = 0
    @State private var base: Double? = nil
    @State private var noteFor: String? = nil
    @State private var finished = false
    @State private var counter = 0
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let letters = ["A", "B", "C", "D", "E"]
    private var split: Bool { AppConfig.split && AppConfig.isPad }

    var body: some View {
        GeometryReader { geo in
            if split {
                HStack(spacing: 0) {
                    pane.frame(width: min(max(leftW, 320), max(320, min(640, geo.size.width - 300))))
                    Rectangle().fill(Color.gray.opacity(0.25)).frame(width: 1)
                        .overlay(handle(total: geo.size.width))
                    DrawingPane(key: unit.first?.id ?? "", pencilOnly: pencilOnly, clearTick: $clearTick)
                        .overlay(alignment: .topTrailing) {
                            Button { clearTick += 1 } label: {
                                Label("Temizle", systemImage: "trash").padding(10)
                                    .background(.thinMaterial, in: Capsule())
                            }.padding(12)
                        }
                }
            } else {
                pane
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .onAppear {
            tried = Set(store.db.attempts.map { $0.qid })
            store.touchSession()
            loadNext()
        }
        .onReceive(ticker) { _ in
            if phase == .solving && !paused && !finished { qSecs += 1; store.tick() }
        }
        .onChange(of: scenePhase) { p in
            if p != .active { paused = true; store.save() } else { store.touchSession() }
        }
        .task(id: counter) {
            guard !finished else { return }
            var n = 3
            while n > 0 {
                phase = .count(n)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                while paused { try? await Task.sleep(nanoseconds: 200_000_000) }
                if Task.isCancelled { return }
                n -= 1
            }
            phase = .solving
        }
        .sheet(isPresented: Binding(get: { noteFor != nil }, set: { if !$0 { noteFor = nil } })) {
            NoteSheet(id: noteFor ?? "")
        }
    }

    // MARK: Sol/ana bölme
    private var pane: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if let f = unit.first, f.group != nil, let p = f.passage { groupBox(p, f) }
                    ForEach(unit) { card($0) }
                    Spacer(minLength: 70)
                }
                .padding(.horizontal, 20).padding(.top, 8)
            }
            bar
        }
        .coordinateSpace(name: "left")
        .onPreferenceChange(FramePK.self) { frames = $0 }
        .overlay { if split { ScribbleLayer { r in scribble(r) } } }
        .overlay(listPanel, alignment: .trailing)
        .overlay(countOverlay)
        .overlay(doneOverlay)
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
            if abs(v.translation.width) > abs(v.translation.height) { showList = v.translation.width < 0 }
        })
    }

    private func handle(total: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 14).fill(Color(.systemBackground))
            .frame(width: 28, height: 80)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.gray.opacity(0.4)))
            .overlay(HStack(spacing: 4) { Capsule().fill(Color.gray).frame(width: 3, height: 30); Capsule().fill(Color.gray).frame(width: 3, height: 30) })
            .shadow(radius: 3)
            .gesture(DragGesture().onChanged { v in
                if base == nil { base = leftW }
                leftW = min(max(base! + v.translation.width, 320), max(320, min(640, total - 300)))
            }.onEnded { _ in base = nil })
            .onTapGesture(count: 2) { leftW = 460 }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { store.save(); dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(.secondary)
            }
            Button { paused.toggle() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill").font(.title3).foregroundColor(.secondary)
            }
            Spacer()
            pill("Oturum \(fmt(Int(store.db.sessionSecs[store.db.session] ?? 0)))", .gray)
            pill("Soru \(fmt(qSecs))", qSecs > target ? .red : .gray)
            (Text("D ") + Text("\(good)").foregroundColor(.green) + Text(" | Y ") + Text("\(bad)").foregroundColor(.red))
                .font(.subheadline.bold())
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 6)
    }

    private func pill(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(c.opacity(0.14)))
            .foregroundColor(c == .gray ? .primary : c)
    }

    private func groupBox(_ p: String, _ q: Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceBadge(text: q.source)
            Text(p).font(.system(size: CGFloat(fontSize)))
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.055, green: 0.486, blue: 0.525).opacity(0.10)))
    }

    private func card(_ q: Question) -> some View {
        let live = store.q(q.id) ?? q
        let w = store.db.review[q.id]?.wrong ?? 0
        let num = q.no.map { "\($0). " } ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if q.group == nil { SourceBadge(text: q.source) }
                Spacer()
                if w > 0 {
                    Text("\(w)").font(.caption.bold()).foregroundColor(.white)
                        .frame(minWidth: 24, minHeight: 24).background(Circle().fill(Color.red))
                }
                Button { store.mutate(q.id) { $0.fav.toggle() } } label: { Image(systemName: live.fav ? "star.fill" : "star") }
                Button { store.mutate(q.id) { $0.hard.toggle() } } label: { Image(systemName: live.hard ? "flag.fill" : "flag") }
                Button { noteFor = q.id } label: { Image(systemName: "square.and.pencil") }
            }
            .foregroundColor(.secondary).buttonStyle(.borderless)
            if let s = q.image, let img = QImage.load(s) {
                Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: 600).background(Color.white)
            }
            if q.group == nil, let p = q.passage {
                (Text(num).bold() + Text(p)).font(.system(size: CGFloat(fontSize)))
                Text(q.stem).bold().font(.system(size: CGFloat(fontSize))).padding(.top, 4)
            } else if q.group != nil {
                (Text(num).bold() + Text(q.stem).bold()).font(.system(size: CGFloat(fontSize)))
            } else {
                (Text(num).bold() + Text(q.stem)).font(.system(size: CGFloat(fontSize)))
            }
            VStack(spacing: 0) {
                ForEach(q.options.indices, id: \.self) { i in
                    OptionRow(letter: letters[i], text: q.options[i], state: state(q, i),
                              ripple: pending == "\(q.id)#\(i)", size: CGFloat(fontSize))
                        .onTapGesture { pick(q, i) }
                        .background(GeometryReader { g in
                            Color.clear.preference(key: FramePK.self, value: ["\(q.id)#\(i)": g.frame(in: .named("left"))])
                        })
                }
            }
        }
    }

    private var bar: some View {
        let done = unit.allSatisfy { chosen[$0.id] != nil || skipped.contains($0.id) }
        return HStack {
            if done {
                Button { next() } label: {
                    Text("Sonraki").bold().frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Capsule().fill(AppConfig.accent)).foregroundColor(.white)
                }
            } else {
                Button { unit.forEach { skip($0) } } label: {
                    Text("Boş bırak").bold().frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Capsule().fill(Color.gray.opacity(0.15)))
                }.foregroundColor(.primary)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 6)
    }

    private var listPanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                ForEach(Array(log.enumerated()), id: \.offset) { i, r in
                    Text("\(i + 1)").font(.caption.bold()).foregroundColor(.white).frame(width: 34, height: 34)
                        .background(Circle().fill(r == true ? Color.green : (r == false ? Color.red : Color.gray)))
                }
            }.padding(10)
        }
        .frame(width: 60)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.vertical, 90)
        .offset(x: showList ? -6 : 70)
        .animation(.easeOut(duration: 0.25), value: showList)
    }

    @ViewBuilder private var countOverlay: some View {
        if case .count(let n) = phase, !finished {
            ZStack {
                Color(.systemBackground)
                VStack(spacing: 24) {
                    Text("\(n)").font(.system(size: 120, weight: .heavy, design: .rounded)).foregroundColor(AppConfig.accent)
                    Button { paused.toggle() } label: {
                        Label(paused ? "Devam" : "Durdur", systemImage: paused ? "play.fill" : "pause.fill")
                            .padding(.horizontal, 22).padding(.vertical, 12).background(Capsule().fill(Color.gray.opacity(0.15)))
                    }.foregroundColor(.primary)
                }
            }
        } else if paused && !finished {
            ZStack {
                Color(.systemBackground)
                Button { paused = false } label: {
                    Label("Devam et", systemImage: "play.fill").font(.title2.bold())
                        .padding(.horizontal, 28).padding(.vertical, 16).background(Capsule().fill(AppConfig.accent)).foregroundColor(.white)
                }
            }
        }
    }

    @ViewBuilder private var doneOverlay: some View {
        if finished {
            VStack(spacing: 16) {
                Text(log.isEmpty ? "Bu seçimde soru yok" : "Bitti").font(.largeTitle.bold())
                if !log.isEmpty { (Text("Doğru ") + Text("\(good)").foregroundColor(.green) + Text(" · Yanlış ") + Text("\(bad)").foregroundColor(.red)).font(.title3) }
                Button("Kapat") { store.save(); dismiss() }.buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemBackground))
        }
    }

    // MARK: Mantık
    private func state(_ q: Question, _ i: Int) -> OptState {
        guard let c = chosen[q.id] else { return .idle }
        if i == c { return c == q.answer ? .right : .wrong }
        if i == q.answer { return .right }
        return .idle
    }

    private func pick(_ q: Question, _ i: Int) {
        guard chosen[q.id] == nil, !skipped.contains(q.id), pending == nil, phase == .solving, !paused else { return }
        pending = "\(q.id)#\(i)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { commit(q, i) }
    }

    private func commit(_ q: Question, _ i: Int) {
        pending = nil
        guard chosen[q.id] == nil else { return }
        chosen[q.id] = i
        let ok = i == q.answer
        if haptic { UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error) }
        if ok { good += 1 } else { bad += 1 }
        log.append(ok)
        store.record(q, chosen: i, secs: Double(max(qSecs - mark, 1)), target: Double(target))
        mark = qSecs
    }

    private func skip(_ q: Question) {
        guard chosen[q.id] == nil, !skipped.contains(q.id) else { return }
        skipped.insert(q.id)
        log.append(nil)
        store.record(q, chosen: nil, secs: Double(max(qSecs - mark, 1)), target: Double(target))
        mark = qSecs
    }

    /// Kalemle şıkkın üzerine yapılan karalama yeterince büyükse o şıkkı seçer (karalama olsa bile).
    private func scribble(_ r: CGRect) -> Bool {
        var best: (String, CGFloat)? = nil
        for (k, f) in frames {
            let o = r.intersection(f)
            if o.isNull { continue }
            if o.height >= f.height * 0.5 && o.width >= f.width * 0.33 {
                let a = o.width * o.height
                if a > (best?.1 ?? 0) { best = (k, a) }
            }
        }
        guard let b = best else { return false }
        let parts = b.0.split(separator: "#")
        guard parts.count == 2, let i = Int(parts[1]),
              let q = unit.first(where: { $0.id == String(parts[0]) }) else { return false }
        pick(q, i)
        return true
    }

    private func next() {
        let sk = unit.filter { skipped.contains($0.id) }
        if !sk.isEmpty { deferred.append(sk) }
        store.save()
        loadNext()
    }

    private func group(of q: Question) -> [Question] {
        guard let g = q.group else { return [q] }
        return store.usable.filter { $0.group == g }.sorted { ($0.no ?? 0) < ($1.no ?? 0) }
    }

    private func loadNext() {
        sinceReview += 1
        var nxt: [Question]? = nil
        if sinceReview >= 10, let r = store.due.filter({ !seen.contains($0.id) }).randomElement() {
            nxt = group(of: r); sinceReview = 0          // her 10 soruda bir çözemediklerinden gelir
        }
        if nxt == nil && sinceReview % 6 == 0 && !deferred.isEmpty { nxt = deferred.removeFirst() }
        if nxt == nil {
            let open = pool.filter { !seen.contains($0.id) }
            let fresh = open.filter { !tried.contains($0.id) }
            if let q = (fresh.isEmpty ? open : fresh).randomElement() { nxt = group(of: q) }
        }
        if nxt == nil && !deferred.isEmpty { nxt = deferred.removeFirst() }
        guard let u = nxt else { finished = true; return }
        u.forEach { seen.insert($0.id) }
        unit = u; chosen = [:]; skipped = []; pending = nil; mark = 0; qSecs = 0
        counter += 1
    }
}
