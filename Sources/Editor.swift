import SwiftUI

@MainActor final class Drawing: ObservableObject {
    @Published var image: CGImage
    var preview: NSImage
    weak var pin: PinView?
    @Published var hideControls = false
    var board = false
    var live = false
    @Published var pages = [CGImage]()
    @Published var style = StrokeStyleOptions()
    @Published var pageIndex = 0
    @Published var background = Color.white
    @Published var past = [[Mark]]()
    @Published var future = [[Mark]]()
    @Published var marks: [Mark] = []
    @Published var brush = Brush.arrow {
        didSet {
            if prefs.bool(forKey: "rememberBrush") { prefs.set(brush.rawValue, forKey: board ? "boardBrush" : "brush") }
        }
    }
    @Published var color = Color.red
    @Published var width = 4.0 {
        didSet { if prefs.bool(forKey: "rememberBrush") { prefs.set(width, forKey: "strokeWidth") } }
    }
    @Published var scale = 1.0
    weak var window: NSWindow?

    init(_ image: CGImage) {
        self.image = image
        preview = image.native
    }
    func checkpoint() {
        past.append(marks)
        if past.count > 50 { past.removeFirst() }
        future.removeAll()
    }
    func add(_ mark: Mark) {
        if mark.brush == .laser {
            marks.append(mark)
            Task { [weak self] in
                for n in 0..<14 {
                    try? await Task.sleep(for: .milliseconds(65))
                    guard let self, let i = self.marks.firstIndex(where: { $0.id == mark.id }) else { return }
                    self.marks[i].style.alpha = 1 - Double(n) / 14
                }
                self?.marks.removeAll { $0.id == mark.id }
            }
        } else {
            checkpoint()
            marks.append(mark)
        }
    }
    func undo() {
        if let previous = past.popLast() {
            future.append(marks)
            marks = previous.filter { $0.brush != .laser }
        }
    }
    func redo() {
        if let next = future.popLast() {
            past.append(marks)
            marks = next.filter { $0.brush != .laser }
        }
    }
    func clear() {
        checkpoint()
        marks.removeAll()
    }
    func load(_ source: CGImage) {
        image = source
        preview = source.native
        scale = 1
        marks = []
        past = []
        future = []
    }
    func snapshot() {
        if let result = render() {
            pages.append(result)
            SnowAir.shared.remember(result)
        }
    }
    func switchPage(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        if pages.indices.contains(pageIndex), let result = render() { pages[pageIndex] = result }
        pageIndex = index
        load(pages[index])
    }
    func newPage(_ color: NSColor) {
        guard let ctx = Images.canvas(width: 1920, height: 1080) else { return }
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        if let page = ctx.makeImage() {
            pages.append(page)
            switchPage(pages.count - 1)
        }
    }
    func close() {
        if !marks.isEmpty && prefs.bool(forKey: "askCancel") {
            let dialog = NSAlert()
            dialog.messageText = "放弃当前标注？"
            dialog.addButton(withTitle: "继续编辑")
            dialog.addButton(withTitle: "放弃")
            if dialog.runModal() != .alertSecondButtonReturn { return }
        }
        window?.close()
    }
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
            showError("无法导出", "图片过大或裁剪区域无效。")
            return
        }
        let app = SnowAir.shared
        switch command {
        case "save": guard save(result) else { return }
        case "apply": pin?.replace(result)
        case "rack":
            app.shelf.append(.image(result))
            app.shelf.show()
            return
        case "translate":
            app.showText("", translate: true, image: result)
            return
        case "ocr":
            app.recognize(result)
            return
        case "pin": app.pin(result)
        default: copyImage(result)
        }
        app.remember(result)
        if !board { window?.close() }
    }
}

struct Surface: NSViewRepresentable {
    @ObservedObject var model: Drawing
    func makeNSView(context: Context) -> Pad { Pad(model) }
    func updateNSView(_ view: Pad, context: Context) { view.needsDisplay = true }
}

final class Pad: NSView {
    let model: Drawing
    var pending: Mark?
    var moving: Int?
    var lastPoint: CGPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) {
        model.undo()
        needsDisplay = true
    }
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
        let p = point(event)
        var mark = Mark(
            brush: model.brush, points: [p], color: NSColor(model.color), width: model.width / ratio, style: model.style
        )
        if mark.brush == .move || mark.brush == .eraser {
            guard let idx = model.marks.lastIndex(where: { $0.hit.insetBy(dx: -4 / ratio, dy: -4 / ratio).contains(p) })
            else { return }
            model.checkpoint()
            if mark.brush == .eraser {
                model.marks.remove(at: idx)
            } else {
                moving = idx
                lastPoint = p
            }
        } else if mark.brush == .text || mark.brush == .watermark {
            if let text = inputText(
                mark.brush.rawValue, initial: mark.brush == .watermark ? Preferences.value("watermark") : "",
                above: window),
                !text.isEmpty
            {
                mark.text = text
                model.add(mark)
            }
        } else if mark.brush == .number {
            let n = model.marks.filter { $0.brush == .number }.count
            let icons = Array("✅❌⭐️🔎💡❤️👍")
            mark.text =
                model.style.series == "字母"
                ? String(UnicodeScalar(65 + n % 26)!)
                : model.style.series == "表情" ? String(icons[n % icons.count]) : String(n + 1)
            model.add(mark)
        } else {
            pending = mark
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        if let moving, let lastPoint, model.marks.indices.contains(moving) {
            model.marks[moving].points = model.marks[moving].points.map {
                CGPoint(x: $0.x + p.x - lastPoint.x, y: $0.y + p.y - lastPoint.y)
            }
            self.lastPoint = p
        } else if pending != nil {
            if !pending!.brush.freehand && pending!.points.count > 1 { pending?.points.removeLast() }
            pending?.points.append(p)
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        defer {
            moving = nil
            lastPoint = nil
            pending = nil
            needsDisplay = true
        }
        if let moving, model.marks.indices.contains(moving), model.marks[moving].brush.filter {
            model.marks[moving].effect = nil
            model.marks[moving].prepare(on: model.image)
        }
        guard var mark = pending else { return }
        guard
            mark.brush.freehand || ([.arrow, .line].contains(mark.brush) && mark.points.count > 1)
                || (mark.box.width > 1 && mark.box.height > 1)
        else { return }
        mark.prepare(on: model.image)
        model.add(mark)
    }

}

struct Editor: View {
    @ObservedObject var model: Drawing
    var body: some View {
        VStack(spacing: 0) {
            if !model.hideControls { EditorTools(model: model) }
            if model.board && !model.hideControls { BoardTools(model: model) }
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
            HStack(spacing: 4) {
                Text("\(Int(model.crop.width)) × \(Int(model.crop.height)) px").monospacedDigit().foregroundStyle(
                    .secondary)
                Spacer()
                Button {
                    model.hideControls.toggle()
                } label: {
                    EditorIcon("显示或隐藏工具栏  ⇧⌘T", symbol: "rectangle.topthird.inset.filled")
                }.keyboardShortcut("t", modifiers: [.command, .shift])
                Menu {
                    Menu("截图回溯") {
                        ForEach(SnowAir.shared.history) { shot in
                            Button {
                                SnowAir.shared.edit(shot.image)
                            } label: {
                                Text(shot.date, style: .time)
                                Text("\(shot.image.width) × \(shot.image.height)")
                            }
                        }
                    }
                    Button("划区翻译") { model.export("translate") }
                    Button("加入晾衣架") { model.export("rack") }
                    ForEach(["png", "jpeg", "heic", "tiff", "pdf", "pptx"], id: \.self) { type in
                        Button("另存为 " + type.uppercased() + "…") {
                            if let result = model.render() {
                                exportPages([result], format: type, quality: prefs.double(forKey: "quality"))
                            }
                        }
                    }
                    ForEach(Transform.allCases, id: \.self) { transform in
                        Button(transform.rawValue) {
                            if let result = model.render() { model.load(transform.apply(result)) }
                        }
                    }
                } label: {
                    EditorIcon("更多", symbol: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Divider().frame(height: 20).padding(.horizontal, 5)
                if model.pin != nil {
                    Button {
                        model.export("apply")
                    } label: {
                        EditorIcon("应用到贴图", symbol: "checkmark.square")
                    }
                }
                Button {
                    model.export("pin")
                } label: {
                    EditorIcon("贴图  ⌘P", .pin)
                }.keyboardShortcut("p")
                Button {
                    model.export("ocr")
                } label: {
                    EditorIcon("识别文字", .ocr)
                }
                Button {
                    model.export("translate")
                } label: {
                    EditorIcon("划区翻译", .translate)
                }
                Divider().frame(height: 20).padding(.horizontal, 5)
                Button {
                    model.export("save")
                } label: {
                    EditorIcon("保存  ⌘S", .save)
                }.keyboardShortcut("s")
                Button {
                    model.close()
                } label: {
                    EditorIcon("取消  Esc", .cancel)
                }.keyboardShortcut(.cancelAction)
                Button {
                    model.export("copy")
                } label: {
                    EditorIcon("复制到剪贴板  ↩", .confirm)
                }.keyboardShortcut(.defaultAction)
            }.buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 7)
        }.frame(minWidth: 780, minHeight: 400).background(Color(nsColor: .windowBackgroundColor)).tint(.pine)
    }
}

extension SnowAir {
    func openBoard() {
        guard let ctx = Images.canvas(width: 2560, height: 1440) else { return }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 2560, height: 1440))
        if let image = ctx.makeImage() { edit(image, board: true) }
    }
    func edit(_ image: CGImage, board: Bool = false, replacing: PinView? = nil, brush: Brush? = nil) {
        let model = Drawing(image)
        model.pin = replacing
        model.board = board
        model.width = min(16, max(1, prefs.double(forKey: "strokeWidth")))
        model.brush = brush ?? Brush(rawValue: Preferences.value(board ? "boardBrush" : "brush")) ?? .arrow
        if board {
            model.pages = [image]
            model.color = .blue
        }
        edit(model)
    }
    func edit(_ model: Drawing) {
        let board = model.board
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

struct EditorTools: View {
    @ObservedObject var model: Drawing
    @State var style = false
    @AppStorage("toolbarSize") var size = 28
    var body: some View {
        VStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(
                        Brush.ordered.filter { tool in
                            !(prefs.stringArray(forKey: "disabledTools") ?? []).contains(tool.rawValue)
                                && (!model.live || (!tool.filter && tool != .crop))
                        }, id: \.self
                    ) { brush in
                        Button {
                            model.brush = brush
                        } label: {
                            EditorIcon(
                                brush.rawValue + "  " + brush.letter, brush.glyph, side: CGFloat(size),
                                selected: model.brush == brush)
                        }.buttonStyle(.plain)
                            .keyboardShortcut(
                                brush.letter.first.map {
                                    KeyboardShortcut(KeyEquivalent(Character($0.lowercased())), modifiers: [])
                                })
                    }
                }
            }
            HStack {
                Text(model.brush.rawValue).frame(minWidth: 55)
                ColorPicker("颜色", selection: $model.color, supportsOpacity: false).labelsHidden()
                Slider(value: $model.width, in: 1...16).frame(width: 84)
                Button {
                    style.toggle()
                } label: {
                    EditorIcon("样式", symbol: "slider.horizontal.3", side: 28)
                }.popover(isPresented: $style) { StrokeOptions(model: model) }
                Divider().frame(height: 18)
                Button {
                    model.undo()
                } label: {
                    EditorIcon("撤销  ⌘Z", .undo, side: 28)
                }.keyboardShortcut("z").disabled(model.past.isEmpty).help("撤销")
                Button {
                    model.redo()
                } label: {
                    EditorIcon("重做  ⇧⌘Z", symbol: "arrow.uturn.forward", side: 28)
                }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.future.isEmpty).help("重做")
                Button {
                    model.clear()
                } label: {
                    EditorIcon("清空标注", symbol: "trash", side: 28)
                }.disabled(model.marks.isEmpty)
                Spacer()
                if model.live {
                    Button("穿透") { InkController.shared.passThrough() }
                    Button("结束标注") { InkController.shared.close() }
                } else {
                    Button {
                        model.scale = max(1, model.scale / 1.5)
                    } label: {
                        EditorIcon("缩小", symbol: "minus.magnifyingglass", side: 28)
                    }
                    Button {
                        model.scale = 1
                    } label: {
                        EditorIcon("适应窗口", symbol: "arrow.up.left.and.arrow.down.right", side: 28)
                    }
                    Button {
                        model.scale = min(16, model.scale * 1.5)
                    } label: {
                        EditorIcon("放大", symbol: "plus.magnifyingglass", side: 28)
                    }
                }
            }.buttonStyle(.plain)
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
}

struct BoardTools: View {
    @ObservedObject var model: Drawing
    @ObservedObject var app = SnowAir.shared
    var body: some View {
        HStack {
            Button {
                model.switchPage(model.pageIndex - 1)
            } label: {
                Image(systemName: "chevron.left")
            }.disabled(model.pageIndex == 0)
            Text("\(model.pageIndex+1) / \(model.pages.count)").monospacedDigit()
            Button {
                model.switchPage(model.pageIndex + 1)
            } label: {
                Image(systemName: "chevron.right")
            }.disabled(model.pageIndex + 1 == model.pages.count)
            ColorPicker("底色", selection: $model.background, supportsOpacity: false).labelsHidden()
            Button("新建色板") { model.newPage(NSColor(model.background)) }
            Button("导入背景…") {
                do {
                    let pages = try Documents.choose()
                    if !pages.isEmpty {
                        let i = model.pages.count
                        model.pages += pages
                        model.switchPage(i)
                    }
                } catch { showError("背景导入失败", error.localizedDescription) }
            }
            Button("快照") { model.snapshot() }
            Menu("页面") {
                Button("删除当前页") {
                    model.pages.remove(at: model.pageIndex)
                    model.pageIndex = min(model.pageIndex, model.pages.count - 1)
                    model.load(model.pages[model.pageIndex])
                }.disabled(model.pages.count == 1)
                Button("导出 PDF…") {
                    model.switchPage(model.pageIndex)
                    exportPages(model.pages, format: "pdf")
                }
                Button("导出 PPTX…") {
                    model.switchPage(model.pageIndex)
                    exportPages(model.pages, format: "pptx")
                }
                Button("全屏 / 退出全屏") { model.window?.toggleFullScreen(nil) }
            }.frame(width: 72)
            Spacer()
            Button(app.recording ? "停止录制" : "录制") { app.run(.record) }
        }.padding(.horizontal, 14).padding(.bottom, 6)
    }
}

@MainActor final class InkController {
    static let shared = InkController()
    private var layer: Overlay?
    private var bar: NSPanel?
    func toggle() {
        if let layer {
            if layer.ignoresMouseEvents {
                layer.ignoresMouseEvents = false
                bar?.orderFrontRegardless()
            } else {
                close()
            }
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
            let ctx = Images.canvas(width: Int(screen.frame.width), height: Int(screen.frame.height)),
            let blank = ctx.makeImage()
        else { return }
        let model = Drawing(blank)
        model.live = true
        model.brush = .pen
        let overlay = Overlay(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.backgroundColor = NSColor.black.withAlphaComponent(0.005)
        overlay.isOpaque = false
        overlay.hasShadow = false
        overlay.level = .floating
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.isReleasedWhenClosed = false
        overlay.contentView = NSHostingView(rootView: Surface(model: model))
        overlay.setFrame(screen.frame, display: true)
        overlay.orderFrontRegardless()
        layer = overlay
        let bar = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 710, height: 85), styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: false)
        bar.title = "轻雪 · 屏幕标注"
        bar.level = .statusBar
        bar.isReleasedWhenClosed = false
        bar.hidesOnDeactivate = false
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bar.contentView = NSHostingView(rootView: EditorTools(model: model).frame(width: 710))
        bar.setFrameTopLeftPoint(CGPoint(x: screen.visibleFrame.midX - 355, y: screen.visibleFrame.maxY - 8))
        bar.orderFrontRegardless()
        self.bar = bar
    }
    func passThrough() {
        layer?.ignoresMouseEvents = true
        bar?.orderOut(nil)
    }
    func close() {
        layer?.close()
        bar?.close()
        layer = nil
        bar = nil
    }
}
