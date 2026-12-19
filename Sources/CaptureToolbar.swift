import CoreText
import SwiftUI

// The upstream icon font is read directly, without registering it on the user's system.
enum SnowIcon: UInt16 {
    case move = 0xe634
    case rect = 0xe632
    case oval = 0xe605
    case polygon = 0xe680
    case star = 0xe681
    case arrow = 0xe637
    case line = 0xe60d
    case pen = 0xe61a
    case marker = 0xe685
    case laser = 0xe619
    case text = 0xe622
    case number = 0xe618
    case mosaic = 0xe628
    case blur = 0xe627
    case patina = 0xe63c
    case highlight = 0xe603
    case invert = 0xe6a1
    case watermark = 0xe60e
    case cover = 0xe629
    case eraser = 0xe606
    case crop = 0xe66e
    case pin = 0xe612
    case ocr = 0xe61d
    case translate = 0xe631
    case scroll = 0xe608
    case movie = 0xe630
    case gif = 0xe688
    case mirror = 0xe66c
    case save = 0xe635
    case cancel = 0xe624
    case confirm = 0xe616
    case undo = 0xe63f
    case play = 0xe646
    case pause = 0xe645
    case speaker = 0xe644
    case mic = 0xe63b
    case mute = 0xe62a

    private static let font: CTFont? = {
        #if TESTING
            let url = URL(fileURLWithPath: "Resources/SnowAirIcons.ttf")
        #else
            guard let url = Bundle.main.url(forResource: "SnowAirIcons", withExtension: "ttf") else { return nil }
        #endif
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        return CTFontCreateWithGraphicsFont(font, 24, nil, nil)
    }()

    var path: CGPath? {
        var code = rawValue
        var glyph = CGGlyph()
        guard let font = Self.font, CTFontGetGlyphsForCharacters(font, &code, &glyph, 1) else { return nil }
        return CTFontCreatePathForGlyph(font, glyph, nil)
    }

    @MainActor var image: NSImage {
        if let cached = Self.images[self] { return cached }
        guard let path else {
            return NSImage(systemSymbolName: "questionmark.square", accessibilityDescription: nil) ?? NSImage()
        }
        let box = path.boundingBoxOfPath
        let icon = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.midX - box.midX, y: rect.midY - box.midY)
            context.addPath(path)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        icon.isTemplate = true
        Self.images[self] = icon
        return icon
    }
    @MainActor private static var images = [SnowIcon: NSImage]()
}

extension Brush {
    var glyph: SnowIcon {
        switch self {
        case .move: return .move
        case .rect: return .rect
        case .oval: return .oval
        case .polygon: return .polygon
        case .star: return .star
        case .arrow: return .arrow
        case .line: return .line
        case .pen: return .pen
        case .marker: return .marker
        case .laser: return .laser
        case .text: return .text
        case .number: return .number
        case .mosaic: return .mosaic
        case .blur: return .blur
        case .patina: return .patina
        case .highlight: return .highlight
        case .invert: return .invert
        case .watermark: return .watermark
        case .cover: return .cover
        case .eraser: return .eraser
        case .crop: return .crop
        }
    }
}

enum ShotAction: Equatable {
    case annotate(Brush)
    case tool(Tool)
    case save, cancel, copy, undo, startVideo, speaker, microphone, animation
    var label: String {
        switch self {
        case .annotate(let brush): return "标注 · " + brush.rawValue
        case .tool(let tool): return tool.info.title
        case .undo: return "撤销标注  ⌘Z"
        case .startVideo: return "开始录制  ↩"
        case .speaker: return "录制系统声音"
        case .microphone: return "录制麦克风"
        case .animation: return "切换视频与动图"
        case .save: return "保存  ⌘S"
        case .cancel: return "取消  Esc"
        case .copy: return "复制到剪贴板  ⌘C"
        }
    }
    var glyph: SnowIcon {
        switch self {
        case .annotate(let brush): return brush.glyph
        case .tool(.pin): return .pin
        case .tool(.ocr): return .ocr
        case .tool(.screenText): return .translate
        case .tool(.scroll): return .scroll
        case .tool(.record): return .movie
        case .tool(.animate): return .gif
        case .tool(.mirror): return .mirror
        case .undo: return .undo
        case .startVideo: return .play
        case .speaker: return .speaker
        case .microphone: return .mic
        case .animation: return .gif
        case .save: return .save
        case .cancel: return .cancel
        case .copy: return .confirm
        default: return .pen
        }
    }
    var needsLiveArea: Bool {
        switch self {
        case .tool(.record), .tool(.animate), .tool(.scroll), .tool(.mirror): return true
        default: return false
        }
    }
}

final class ShotButton: NSButton {
    let command: ShotAction
    var selected = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    init(_ command: ShotAction, size: CGFloat, enabled: Bool) {
        self.command = command
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        image = command.glyph.image
        toolTip = command.label
        setAccessibilityLabel(command.label)
        isEnabled = enabled
        focusRingType = .none
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate],
                owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    var pointer: NSCursor { isEnabled ? .pointingHand : .arrow }
    override func cursorUpdate(with event: NSEvent) { pointer.set() }
    override func mouseEntered(with event: NSEvent) {
        hovering = isEnabled
        pointer.set()
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if let bar = superview as? CaptureToolbar {
            let point = bar.convert(event.locationInWindow, from: nil)
            if bar.bounds.contains(point) { bar.pointer(at: point).set() }
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovering || isHighlighted || selected) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        let color: NSColor
        switch command {
        case .cancel: color = NSColor(srgbRed: 1, green: 0.22, blue: 0.235, alpha: 1)
        case .copy, .startVideo: color = NSColor(srgbRed: 0.204, green: 0.78, blue: 0.35, alpha: 1)
        default: color = selected && isEnabled ? .systemGreen : .labelColor.withAlphaComponent(isEnabled ? 0.78 : 0.26)
        }
        guard let context = NSGraphicsContext.current?.cgContext, let path = command.glyph.path else {
            image?.draw(in: bounds.insetBy(dx: 5, dy: 5))
            return
        }
        let box = path.boundingBoxOfPath
        let scale = min(25, bounds.width * 0.67) / 24
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.scaleBy(x: scale, y: isFlipped ? -scale : scale)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.addPath(path)
        color.setFill()
        context.fillPath()
    }
}

final class CaptureToolbar: NSView {
    private var separators = [CGFloat]()
    private var drag: CGPoint?
    private let perform: (ShotAction) -> Void
    var buttons: [ShotButton] { subviews.compactMap { $0 as? ShotButton } }
    init(width: CGFloat, liveArea: Bool, recording: RecordingOptions? = nil, perform: @escaping (ShotAction) -> Void) {
        self.perform = perform
        let hidden = prefs.stringArray(forKey: "disabledTools") ?? []
        let brushes = Brush.ordered.filter {
            [.rect, .arrow, .pen, .text, .number, .mosaic, .eraser].contains($0) && !hidden.contains($0.rawValue)
        }
        let groups: [[ShotAction]] =
            recording != nil
            ? [[.startVideo], [.speaker, .microphone], [.animation], [.cancel]]
            : [
                brushes.map(ShotAction.annotate) + (brushes.isEmpty ? [] : [.undo]),
                [.tool(.pin), .tool(.ocr), .tool(.screenText), .tool(.scroll)],
                [.tool(.record), .tool(.animate), .tool(.mirror)],
                [.save, .cancel, .copy],
            ].filter { !$0.isEmpty }
        let count = groups.flatMap { $0 }.count
        let side = min(
            CGFloat(max(30, min(44, prefs.integer(forKey: "toolbarSize") + 8))),
            floor((width - 48 - CGFloat(groups.count - 1) * 11) / CGFloat(count)))
        super.init(frame: .zero)
        let theme = Preferences.value("toolbarTheme")
        if theme != "auto" { appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua) }
        var x: CGFloat = 29
        for (index, group) in groups.enumerated() {
            if index != 0 {
                separators.append(x + 5)
                x += 11
            }
            for item in group {
                let button = ShotButton(item, size: side, enabled: item != .undo && (!item.needsLiveArea || liveArea))
                button.setFrameOrigin(CGPoint(x: x, y: 5))
                button.target = self
                button.action = #selector(activated(_:))
                addSubview(button)
                x += side
            }
        }
        if let recording { configureRecording(recording) }
        setFrameSize(NSSize(width: x + 6, height: side + 10))
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate], owner: self, userInfo: nil))
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 7
        self.shadow = shadow
    }
    required init?(coder: NSCoder) { fatalError() }
    func configureDrawing(_ brush: Brush?, liveArea: Bool) {
        for button in buttons {
            if case .annotate(let tool) = button.command { button.selected = tool == brush }
            if button.command.needsLiveArea { button.isEnabled = liveArea && brush == nil }
            if button.command == .undo { button.isEnabled = brush != nil }
        }
    }
    func configureRecording(_ options: RecordingOptions) {
        for button in buttons {
            switch button.command {
            case .animation:
                button.selected = options.animated
                button.toolTip = options.animated ? "当前为动图，点击切换到 MP4" : "当前为 MP4，点击切换到动图"
            case .speaker, .microphone:
                button.isEnabled = !options.animated
                button.selected = button.command == .speaker ? options.audio : options.mic
                button.toolTip =
                    button.command.label + (options.animated ? " · 动图无声" : button.selected ? " · 已开启" : " · 已关闭")
            default: continue
            }
            button.setAccessibilityLabel(button.toolTip)
        }
    }
    @objc private func activated(_ sender: ShotButton) { perform(sender.command) }
    func pointer(at point: CGPoint) -> NSCursor {
        if drag != nil { return .closedHand }
        return buttons.first { $0.frame.contains(point) }?.pointer ?? .openHand
    }
    override func cursorUpdate(with event: NSEvent) { pointer(at: convert(event.locationInWindow, from: nil)).set() }
    override func mouseDown(with event: NSEvent) {
        guard let parent = superview else { return }
        let point = parent.convert(event.locationInWindow, from: nil)
        drag = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag, let parent = superview else { return }
        let p = parent.convert(event.locationInWindow, from: nil)
        setFrameOrigin(
            CGPoint(
                x: max(0, min(parent.bounds.width - frame.width, p.x - drag.x)),
                y: max(0, min(parent.bounds.height - frame.height, p.y - drag.y))))
    }
    override func mouseUp(with event: NSEvent) {
        drag = nil
        NSCursor.openHand.set()
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.15, alpha: 1) : .white).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.13).setStroke()
        path.stroke()
        NSColor.labelColor.withAlphaComponent(0.17).setFill()
        for x in separators { NSRect(x: x, y: 10, width: 1, height: bounds.height - 20).fill() }
        NSColor.labelColor.withAlphaComponent(0.38).setFill()
        for x in [12, 17] {
            for offset in [-5, 0, 5] {
                NSBezierPath(
                    ovalIn: NSRect(x: CGFloat(x), y: bounds.midY + CGFloat(offset) - 1, width: 2.5, height: 2.5)
                ).fill()
            }
        }
    }
}

// Keep the cursor local to the control, including when a button disappears while hovered.
struct HandPointer: NSViewRepresentable {
    final class Region: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() { addCursorRect(visibleRect, cursor: .pointingHand) }
    }
    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {}
}

struct EditorIcon: View {
    let name: String
    let glyph: SnowIcon?
    let symbol: String?
    var side: CGFloat
    var selected: Bool
    @Environment(\.isEnabled) var enabled
    @State private var hover = false
    init(_ name: String, _ glyph: SnowIcon? = nil, symbol: String? = nil, side: CGFloat = 34, selected: Bool = false) {
        self.name = name
        self.glyph = glyph
        self.symbol = symbol
        self.side = side
        self.selected = selected
    }
    var tint: Color {
        if glyph == .cancel { return Color(red: 1, green: 0.22, blue: 0.235) }
        if glyph == .confirm { return Color(red: 0.204, green: 0.78, blue: 0.35) }
        return selected ? Color(red: 0.12, green: 0.72, blue: 0.32) : Color.primary.opacity(0.82)
    }
    var body: some View {
        Group {
            if let glyph {
                Image(nsImage: glyph.image).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: side * 0.7, height: side * 0.7)
            } else {
                Image(systemName: symbol ?? "ellipsis").font(.system(size: side * 0.48, weight: .medium))
            }
        }
        .foregroundStyle(tint)
        .frame(width: side, height: side)
        .background(
            selected ? Color.pine.opacity(0.14) : hover && enabled ? Color.primary.opacity(0.08) : Color.clear,
            in: .rect(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .background { if enabled { HandPointer() } }
        .onHover { hover = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}
