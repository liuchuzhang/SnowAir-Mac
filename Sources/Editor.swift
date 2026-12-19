import SwiftUI

enum Brush: String, CaseIterable {
    case pen = "画笔"
    case rect = "矩形"
    case oval = "椭圆"
    case arrow = "箭头"
    case text = "文字"
    case cover = "遮挡"
    case crop = "裁剪"
    var icon: String {
        switch self {
        case .pen: return "pencil.tip"
        case .rect: return "rectangle"
        case .oval: return "oval"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .cover: return "rectangle.fill"
        case .crop: return "crop"
        }
    }
}

struct Mark {
    var brush: Brush
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""
    var box: CGRect {
        let a = points[0]
        let b = points.last!
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func draw() {
        let a = points[0]
        let b = points.last!
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.set()
        switch brush {
        case .pen:
            path.move(to: a)
            for p in points.dropFirst() { path.line(to: p) }
            if points.count == 1 {
                NSBezierPath(ovalIn: CGRect(origin: a, size: .zero).insetBy(dx: -width / 2, dy: -width / 2)).fill()
            }
        case .rect: path.appendRect(box)
        case .oval: path.appendOval(in: box)
        case .arrow:
            let angle = atan2(b.y - a.y, b.x - a.x)
            path.move(to: a)
            path.line(to: b)
            for delta in [-0.48, 0.48] {
                path.move(to: b)
                path.line(to: CGPoint(x: b.x - width * 5 * cos(angle + delta), y: b.y - width * 5 * sin(angle + delta)))
            }
        case .text:
            (text as NSString).draw(
                at: a,
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: max(16, width * 6), weight: .semibold), .foregroundColor: color,
                ])
            return
        case .cover:
            color.withAlphaComponent(1).setFill()
            box.fill()
            return
        case .crop:
            NSColor.systemGreen.setStroke()
            path.setLineDash([6, 4], count: 2, phase: 0)
            path.lineWidth = 2
            path.appendRect(box)
        }
        path.stroke()
    }
}

@MainActor final class Drawing: ObservableObject {
    let image: CGImage
    let preview: NSImage
    @Published var marks: [Mark] = []
    @Published var undone: [Mark] = []
    @Published var brush = Brush.arrow
    @Published var color = Color.red
    @Published var width = 4.0
    @Published var scale = 1.0
    weak var window: NSWindow?

    init(_ image: CGImage) {
        self.image = image
        preview = image.native
    }
    func undo() { if let mark = marks.popLast() { undone.append(mark) } }
    func redo() { if let mark = undone.popLast() { marks.append(mark) } }
    var crop: CGRect {
        marks.last(where: { $0.brush == .crop })?.box.integral.intersection(CGRect(origin: .zero, size: image.size))
            ?? CGRect(origin: .zero, size: image.size)
    }

    func render() -> CGImage? {
        if marks.isEmpty { return image }
        guard let ctx = Images.canvas(width: image.width, height: image.height) else { return nil }
        ctx.draw(image, in: CGRect(origin: .zero, size: image.size))
        ctx.translateBy(x: 0, y: CGFloat(image.height))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for mark in marks where mark.brush != .crop { mark.draw() }
        NSGraphicsContext.restoreGraphicsState()
        guard let result = ctx.makeImage() else { return nil }
        if crop.size == image.size { return result }
        return Images.detachedCrop(result, to: crop)
    }

    func export(_ command: String) {
        guard let result = render() else {
            alert("无法导出", "图片过大或裁剪区域无效。")
            return
        }
        let app = SnowAir.shared
        switch command {
        case "save": guard save(result) else { return }
        case "ocr":
            app.recognize(result)
            return
        case "pin": app.pin(result)
        default: copyImage(result)
        }
        app.remember(result)
        window?.close()
    }
}

private struct Surface: NSViewRepresentable {
    @ObservedObject var model: Drawing
    func makeNSView(context: Context) -> Pad { Pad(model) }
    func updateNSView(_ view: Pad, context: Context) { view.needsDisplay = true }
}

private final class Pad: NSView {
    let model: Drawing
    var pending: Mark?
    override var isFlipped: Bool { true }
    var ratio: CGFloat { max(0.001, bounds.width / CGFloat(model.image.width)) }
    init(_ model: Drawing) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func draw(_ dirtyRect: NSRect) {
        model.preview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.scaleBy(x: ratio, y: ratio)
        for mark in model.marks where mark.brush != .crop { mark.draw() }
        pending?.draw()
        if model.marks.contains(where: { $0.brush == .crop }) && pending?.brush != .crop {
            let shade = NSBezierPath(rect: CGRect(origin: .zero, size: model.image.size))
            shade.appendRect(model.crop)
            shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.54).setFill()
            shade.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(bounds.width, p.x)) / ratio, y: max(0, min(bounds.height, p.y)) / ratio)
    }
    override func mouseDown(with event: NSEvent) {
        var mark = Mark(
            brush: model.brush, points: [point(event)], color: NSColor(model.color), width: model.width / ratio)
        if mark.brush == .text {
            let alert = NSAlert()
            alert.messageText = "添加文字"
            let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 25))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "添加")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn && !field.stringValue.isEmpty {
                mark.text = field.stringValue
                model.marks.append(mark)
                model.undone = []
            }
        } else {
            pending = mark
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard pending != nil else { return }
        if pending?.brush != .pen && pending!.points.count > 1 { pending?.points.removeLast() }
        pending?.points.append(point(event))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let mark = pending else { return }
        pending = nil
        needsDisplay = true
        guard
            mark.brush == .pen || (mark.brush == .arrow && mark.points.count > 1)
                || (mark.box.width > 1 && mark.box.height > 1)
        else { return }
        model.marks.append(mark)
        model.undone = []
    }
}

struct Editor: View {
    @ObservedObject var model: Drawing
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ForEach(Brush.allCases, id: \.self) { brush in
                    Button {
                        model.brush = brush
                    } label: {
                        Image(systemName: brush.icon).frame(width: 30, height: 28)
                            .background(
                                model.brush == brush ? Color.pine.opacity(0.2) : .clear, in: .rect(cornerRadius: 6))
                    }.buttonStyle(.plain).help(brush.rawValue)
                }
                Divider()
                ColorPicker("颜色", selection: $model.color, supportsOpacity: false).labelsHidden()
                Slider(value: $model.width, in: 1...14).frame(width: 68).help("粗细")
                Divider()
                Button {
                    model.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .keyboardShortcut("z").disabled(model.marks.isEmpty).help("撤销")
                Button {
                    model.redo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.undone.isEmpty).help("重做")
                Spacer()
                Button {
                    model.scale = max(1, model.scale / 1.5)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                Button {
                    model.scale = 1
                } label: {
                    Text("适应")
                }
                Button {
                    model.scale = min(12, model.scale * 1.5)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
            }.padding(.horizontal, 14).frame(height: 46)
            Divider()
            GeometryReader { geo in
                let size = model.image.size
                let ratio = min((geo.size.width - 32) / size.width, (geo.size.height - 32) / size.height) * model.scale
                ScrollView([.horizontal, .vertical]) {
                    Surface(model: model)
                        .frame(width: size.width * ratio, height: size.height * ratio)
                        .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
            }.background(Color.muted)
            Divider()
            HStack {
                Text("\(Int(model.crop.width)) × \(Int(model.crop.height)) px").monospacedDigit().foregroundStyle(
                    .secondary)
                Spacer()
                Button("取消") { model.window?.close() }.keyboardShortcut(.cancelAction)
                Button {
                    model.export("ocr")
                } label: {
                    Label("识别", systemImage: "text.viewfinder")
                }
                Button {
                    model.export("pin")
                } label: {
                    Label("贴图", systemImage: "pin")
                }.keyboardShortcut("p")
                Button {
                    model.export("save")
                } label: {
                    Label("保存", systemImage: "square.and.arrow.down")
                }.keyboardShortcut("s")
                Button {
                    model.export("copy")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.padding(14)
        }.frame(minWidth: 720, minHeight: 350).tint(.pine)
    }
}

extension SnowAir {
    func openBoard() {
        guard let ctx = Images.canvas(width: 2560, height: 1440) else { return }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 2560, height: 1440))
        if let image = ctx.makeImage() { edit(image, board: true) }
    }
    func edit(_ image: CGImage, board: Bool = false) {
        let model = Drawing(image)
        if board {
            model.brush = .pen
            model.color = .blue
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 940, height: 640),
            styleMask: [.closable, .titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = board ? "轻雪 · 演示白板" : "轻雪 · 图片标注"
        model.window = window
        window.contentView = NSHostingView(rootView: Editor(model: model))
        window.center()
        present(window)
        if board { window.zoom(nil) }
    }
}
