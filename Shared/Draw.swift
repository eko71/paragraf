import SwiftUI
import PencilKit

enum Drawings {
    static func url(_ key: String) -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(AppConfig.id)_drawings")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(stableHash(key) + ".pkd")
    }
    static func load(_ key: String) -> PKDrawing {
        if let d = try? Data(contentsOf: url(key)), let x = try? PKDrawing(data: d) { return x }
        return PKDrawing()
    }
}

/// Sağdaki yazı/çizim alanı. Apple Pencil ile çalışır; her soru için çizim ayrı saklanır.
struct DrawingPane: UIViewRepresentable {
    let key: String
    let pencilOnly: Bool
    @Binding var clearTick: Int

    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> PKCanvasView {
        let v = PKCanvasView()
        v.backgroundColor = .white
        v.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        v.delegate = context.coordinator
        context.coordinator.view = v
        let tp = PKToolPicker()
        context.coordinator.picker = tp
        tp.setVisible(true, forFirstResponder: v)
        tp.addObserver(v)
        DispatchQueue.main.async { v.becomeFirstResponder() }
        return v
    }

    func updateUIView(_ v: PKCanvasView, context: Context) {
        v.drawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        let c = context.coordinator
        if c.key != key { c.key = key; v.drawing = Drawings.load(key) }
        if c.clear != clearTick { c.clear = clearTick; v.drawing = PKDrawing() }
    }

    final class Coord: NSObject, PKCanvasViewDelegate {
        var key = ""
        var clear = 0
        weak var view: PKCanvasView?
        var picker: PKToolPicker?
        func canvasViewDrawingDidChange(_ cv: PKCanvasView) {
            guard !key.isEmpty else { return }
            try? cv.drawing.dataRepresentation().write(to: Drawings.url(key))
        }
    }
}

/// Sadece kalem dokunuşunu yakalar; parmak ve normal dokunuşlar alttaki şıklara/kaydırmaya geçer.
final class PassCanvas: PKCanvasView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let t = event?.allTouches?.first, t.type == .pencil else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// Şıkkın üzerine kalemle karalayınca o şıkkı seçtirmek için saydam katman.
struct ScribbleLayer: UIViewRepresentable {
    var onBounds: (CGRect) -> Bool

    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> PKCanvasView {
        let v = PassCanvas()
        v.backgroundColor = .clear
        v.isOpaque = false
        v.drawingPolicy = .pencilOnly
        v.tool = PKInkingTool(.pen, color: UIColor.systemRed.withAlphaComponent(0.7), width: 3)
        v.isScrollEnabled = false
        v.delegate = context.coordinator
        return v
    }
    func updateUIView(_ v: PKCanvasView, context: Context) { context.coordinator.onBounds = onBounds }

    final class Coord: NSObject, PKCanvasViewDelegate {
        var onBounds: ((CGRect) -> Bool)?
        var work: DispatchWorkItem?
        func canvasViewDrawingDidChange(_ cv: PKCanvasView) {
            work?.cancel()
            let b = cv.drawing.bounds
            guard !b.isNull, !b.isEmpty else { return }
            let hit = onBounds?(b) == true
            let w = DispatchWorkItem { cv.drawing = PKDrawing() }
            work = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (hit ? 0.6 : 2.5), execute: w)
        }
    }
}
