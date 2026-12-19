import AVFoundation
import AppKit
import ScreenCaptureKit

extension Tool {
    var picksWindow: Bool { self == .window || self == .windowMirror }
}

struct Display {
    let screen: NSScreen
    let source: SCDisplay
    let snapshot: CGImage

    @MainActor func output(_ rect: CGRect, drawing: Drawing?) -> CGImage? {
        // Never fall back to an unredacted image on a rendering failure.
        if let drawing { return drawing.render() }
        return Images.detachedCrop(snapshot, to: pixels(rect))
    }

    static func pixels(_ rect: CGRect, in size: CGSize, width: Int, height: Int) -> CGRect {
        rect.applying(CGAffineTransform(scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height))
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }

    func pixels(_ rect: CGRect) -> CGRect {
        Self.pixels(rect, in: screen.frame.size, width: snapshot.width, height: snapshot.height)
    }

    @MainActor static func load(_ screen: NSScreen, _ content: SCShareableContent) async throws -> Display {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Failure("显示器已断开。") }
        let excluded = content.applications.filter { $0.ignored }
        let filter =
            excluded.isEmpty
            ? SCContentFilter(display: display, excludingWindows: [])
            : SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = prefs.bool(forKey: "captureMouse")
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Display(screen: screen, source: display, snapshot: image)
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Reframing requires the surrounding pixels. These frames are opt-in and never archived.
struct CaptureTrail {
    struct Frame {
        let id: UUID
        let screenID: UInt32
        let image: CGImage
        let rect: CGRect
    }
    private(set) var frames = [Frame]()
    mutating func add(_ frame: Frame, limit: Int) {
        guard limit > 0 else {
            frames.removeAll()
            return
        }
        frames.removeAll { $0.image === frame.image && $0.rect == frame.rect }
        frames.insert(frame, at: 0)
        var bytes = 0
        frames = Array(
            frames.prefix(limit).prefix {
                bytes += $0.image.bytesPerRow * $0.image.height
                return bytes <= 192_000_000
            })
    }
    mutating func prune(_ ids: Set<UUID>) { frames.removeAll { !ids.contains($0.id) } }
}

@MainActor
final class Capture {
    var trail = CaptureTrail()
    func rememberFrame(_ display: Display, _ rect: CGRect, crop: CGImage) {
        guard let shot = app.history.first, shot.image === crop else { return }
        trail.add(
            .init(id: shot.id, screenID: display.source.displayID, image: display.snapshot, rect: rect),
            limit: prefs.integer(forKey: "trailCount"))
    }
    private var overlays = [NSWindow]()
    private var lastRect: CGRect? {
        get { prefs.string(forKey: "lastRect").map(NSRectFromString) }
        set { prefs.set(newValue.map(NSStringFromRect), forKey: "lastRect") }
    }
    private var cancel: (() -> Void)?
    private var recorder: MovieSession?
    private var scroll: ScrollSession?
    private(set) var busy = false
    private var app: SnowAir { .shared }

    func begin(_ tool: Tool, cancel: @escaping () -> Void) {
        busy = true
        self.cancel = cancel
        let screens = NSScreen.screens
        let current = screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screens.first
        Task {
            do {
                if tool == .delay {
                    try await Task.sleep(for: .seconds(min(60, max(1, prefs.integer(forKey: "delay")))))
                } else {
                    try await Task.sleep(for: .milliseconds(180))
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                if tool == .again {
                    guard let rect = lastRect,
                        let screen = screens.first(where: {
                            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue
                                == prefs.integer(forKey: "lastDisplay")
                        }), CGRect(origin: .zero, size: screen.frame.size).contains(rect)
                    else { throw Failure("请先完成一次区域截图。") }
                    let display = try await Display.load(screen, content)
                    guard let result = Images.detachedCrop(display.snapshot, to: display.pixels(rect)) else {
                        throw Failure("选区已失效。")
                    }
                    complete(result, tool)
                    return
                }
                if tool == .front {
                    guard let screen = current,
                        let target = content.windows.first(where: { window in
                            window.windowLayer == 0 && window.frame.width > 30 && window.frame.height > 30
                                && window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
                                && window.owningApplication?.ignored != true
                        })
                    else { throw Failure("没有可截取的前台窗口。") }
                    let config = SCStreamConfiguration()
                    config.width = Int(target.frame.width * screen.backingScaleFactor)
                    config.height = Int(target.frame.height * screen.backingScaleFactor)
                    config.showsCursor = prefs.bool(forKey: "captureMouse")
                    config.ignoreShadowsSingleWindow = true
                    complete(
                        try await SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config),
                        tool)
                    return
                }
                if tool == .full, let current {
                    let display = try await Display.load(current, content)
                    complete(display.snapshot, tool)
                    return
                }
                var displays: [Display] = []
                for screen in screens { displays.append(try await Display.load(screen, content)) }
                guard !displays.isEmpty else { throw Failure("未找到可用的显示器。") }
                NSApp.activate()
                for display in displays {
                    let screen = display.screen
                    let window = Overlay(
                        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.level = .screenSaver
                    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                    window.acceptsMouseMovedEvents = true
                    let view = Selection(
                        display, tool, windows: content.windows.filter { $0.owningApplication?.ignored != true }
                    ) { [weak self] selectedDisplay, rect, target, action, drawing, options in
                        self?.select(
                            selectedDisplay, rect: rect, target: target, tool: action, drawing: drawing,
                            options: options)
                    }
                    window.contentView = view
                    window.setFrame(screen.frame, display: true)
                    window.makeFirstResponder(view)
                    window.orderFrontRegardless()
                    overlays.append(window)
                    if screen == current { window.makeKey() }
                }
            } catch { fail(error) }
        }
    }

    private func select(
        _ display: Display, rect: CGRect?, target: SCWindow?, tool: Tool, drawing: Drawing?, options: RecordingOptions?
    ) {
        guard !overlays.isEmpty else { return }
        overlays.forEach { $0.close() }
        overlays.removeAll()
        guard let rect else {
            reset(restore: true)
            return
        }
        if !tool.picksWindow && tool != .front {
            lastRect = rect
            prefs.set(Int(display.source.displayID), forKey: "lastDisplay")
        }
        if let target {
            Task {
                do {
                    let filter = SCContentFilter(desktopIndependentWindow: target)
                    let config = SCStreamConfiguration()
                    config.showsCursor = prefs.bool(forKey: "captureMouse")
                    config.ignoreShadowsSingleWindow = true
                    config.width = Int(target.frame.width * display.screen.backingScaleFactor)
                    config.height = Int(target.frame.height * display.screen.backingScaleFactor)
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    if tool == .windowMirror {
                        reset()
                        app.pin(image, mirror: true).mirror(display.source, rect: target.frame, target: target)
                    } else {
                        complete(image, tool)
                    }
                } catch { fail(error) }
            }
        } else if let options {
            record(display, rect, options: options)
        } else if tool == .mirror {
            reset()
            if let image = Images.detachedCrop(display.snapshot, to: display.pixels(rect)) {
                app.pin(image, mirror: true).mirror(display.source, rect: rect)
            }
        } else if tool == .scroll {
            app.scrolling = true
            app.refreshMenu()
            let session = ScrollSession(display, rect: rect)
            scroll = session
            session.start { [weak self] result in
                guard let self else { return }
                self.scroll = nil
                self.app.scrolling = false
                self.app.refreshMenu()
                switch result {
                case .success(let image): self.complete(image, .scroll)
                case .failure(is CancellationError): self.reset(restore: true)
                case .failure(let error): self.fail(error)
                }
            }
        } else if let image = display.output(rect, drawing: drawing) {
            complete(image, tool, drawing: drawing)
            if [.area, .delay].contains(tool) { rememberFrame(display, rect, crop: image) }
        } else {
            fail(Failure("选区无效，请重试。"))
        }
    }

    func finishScroll() { scroll?.finish() }
    func stopRecording(copy: Bool = false) { recorder?.stop(copy: copy) }
    func cancelRecording() { recorder?.stop(discard: true) }
    func togglePause() {
        if let recorder { recorder.pause() } else if let scroll { scroll.togglePause() } else { NSSound.beep() }
    }
    private func record(_ display: Display, _ rect: CGRect, options: RecordingOptions) {
        let recorder = MovieSession(display, rect: rect, options: options)
        self.recorder = recorder
        app.recording = true
        app.recordState("录制中")
        recorder.start { [weak self] result in
            guard let self else { return }
            let copyResult = self.recorder?.copyResult == true
            self.endRecording()
            switch result {
            case .failure(is CancellationError): self.reset(restore: true)
            case .failure(let error): self.fail(error)
            case .success(let url):
                self.reset()
                self.app.archive.media.insert(Record(group: "video", files: [url]), at: 0)
                if copyResult {
                    Clip.files([url]).write(to: .general)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    private func endRecording() {
        recorder = nil
        app.recording = false
        app.refreshMenu()
    }

    private func complete(_ image: CGImage, _ tool: Tool, drawing: Drawing? = nil) {
        reset()
        app.receive(image, tool: tool, drawing: drawing)
    }

    private func fail(_ error: Error) {
        reset(restore: true)
        showError("未能完成捕捉", error.localizedDescription)
    }

    private func reset(restore: Bool = false) {
        busy = false
        if restore { cancel?() }
        cancel = nil
    }
}

final class Overlay: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class Selection: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var image: NSImage
    private var display: Display
    private let current: Display
    private var liveSelection = CGRect.zero
    private var trailIndex = 0
    private var trail = [CaptureTrail.Frame]()
    private var resizeHandle: Int?
    private var handles: [CGPoint] {
        let r = selection
        return [
            (r.minX, r.minY), (r.midX, r.minY), (r.maxX, r.minY), (r.maxX, r.midY),
            (r.maxX, r.maxY), (r.midX, r.maxY), (r.minX, r.maxY), (r.minX, r.midY),
        ].map { CGPoint(x: $0.0, y: $0.1) }
    }
    private let tool: Tool
    private var recording: RecordingOptions?
    private let done: (Display, CGRect?, SCWindow?, Tool, Drawing?, RecordingOptions?) -> Void
    private var cursor: CGPoint?
    private var toolbar: CaptureToolbar?
    private var pad: Pad?
    private var liveArea: Bool { trailIndex == 0 && min(selection.width, selection.height) >= 64 }
    private var dragOrigin: CGPoint?
    private var dragFrame = CGRect.zero
    private var color: String?
    private func finish(_ rect: CGRect?, _ window: SCWindow?, _ action: Tool? = nil) {
        NSCursor.arrow.set()
        done(display, rect, window, action ?? tool, pad?.model, recording)
    }
    private let windows: [SCWindow]
    private var start: CGPoint?
    private var selection: CGRect = .zero
    private var target: SCWindow?
    private var hint: String {
        switch tool {
        case .window, .windowMirror: return "单击选择窗口"
        case .record, .animate: return "拖选录制范围 · 按 R 复用选区 · 回车开始"
        case .scroll: return "框选滚动内容，避开固定栏"
        default: return "拖动选择区域 · C 复制色值 · 空格复用选区" + (trail.isEmpty ? "" : " · ↑↓ 回溯")
        }
    }

    init(
        _ display: Display, _ tool: Tool, windows: [SCWindow],
        done: @escaping (Display, CGRect?, SCWindow?, Tool, Drawing?, RecordingOptions?) -> Void
    ) {
        self.display = display
        current = display
        self.tool = tool
        if tool == .record || tool == .animate { recording = RecordingOptions(animated: tool == .animate) }
        self.done = done
        self.windows = windows.filter { $0.windowLayer == 0 && $0.frame.width > 20 && $0.frame.height > 20 }
        image = NSImage(cgImage: display.snapshot, size: display.screen.frame.size)
        super.init(frame: CGRect(origin: .zero, size: display.screen.frame.size))
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.inVisibleRect, .activeAlways, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited],
                owner: self, userInfo: nil))
        if allowsTools && recording == nil {
            trail = SnowAir.shared.capture.trail.frames.filter {
                $0.screenID == display.source.displayID && $0.image.size == display.snapshot.size
                    && bounds.contains($0.rect)
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func handle(at point: CGPoint) -> Int? {
        handles.firstIndex { abs($0.x - point.x) <= 6 && abs($0.y - point.y) <= 6 }
    }
    private func updatePointer(at point: CGPoint) {
        if let toolbar, toolbar.frame.contains(point) {
            toolbar.pointer(at: toolbar.convert(point, from: self)).set()
        } else if let pad {
            (pad.model.brush == .move && selection.contains(point) ? NSCursor.openHand : .crosshair).set()
        } else if let index = resizeHandle ?? (toolbar == nil ? nil : handle(at: point)) {
            let positions: [NSCursor.FrameResizePosition] = [
                .topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left,
            ]
            NSCursor.frameResize(position: positions[index], directions: .all).set()
        } else if dragOrigin != nil {
            NSCursor.closedHand.set()
        } else if toolbar != nil && selection.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
    override func cursorUpdate(with event: NSEvent) { updatePointer(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { cursorUpdate(with: event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let pad, event.charactersIgnoringModifiers?.lowercased() == "z" {
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if mods == .command || mods == [.command, .shift] {
                if mods.contains(.shift) { pad.model.redo() } else { pad.model.undo() }
                pad.needsDisplay = true
                return true
            }
        }
        if recording == nil, toolbar != nil, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "c" {
                selectTool(.copy)
                return true
            }
            if event.charactersIgnoringModifiers == "s" {
                selectTool(.save)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish(nil, nil)
        case 126, 125:
            let next = trailIndex + (event.keyCode == 126 ? 1 : -1)
            guard pad == nil, start == nil, dragOrigin == nil, (0...trail.count).contains(next) else { return }
            if trailIndex == 0 { liveSelection = selection }
            trailIndex = next
            if next == 0 {
                display = current
                selection = liveSelection
            } else {
                let old = trail[next - 1]
                display = Display(
                    screen: current.screen, source: current.source, snapshot: old.image)
                selection = old.rect
            }
            color = nil
            cursor = nil
            image = NSImage(cgImage: display.snapshot, size: bounds.size)
            toolbar?.removeFromSuperview()
            toolbar = nil
            if !selection.isEmpty { showToolbar() } else { NSCursor.crosshair.set() }
            needsDisplay = true
        case 36, 76:
            if recording != nil {
                if selection.isEmpty {
                    selection = bounds
                    showToolbar()
                    needsDisplay = true
                } else {
                    selectTool(.startVideo)
                }
            } else if tool.picksWindow {
                if let target { finish(selection, target) }
            } else {
                finish(selection.isEmpty ? bounds : selection, nil)
            }
        case 49, 15:
            guard pad == nil else { return }
            if let value = prefs.string(forKey: "lastRect"), !tool.picksWindow {
                let rect = NSRectFromString(value)
                if bounds.contains(rect), rect.width >= minimum, rect.height >= minimum {
                    selection = rect
                    if allowsTools { showToolbar() }
                    needsDisplay = true
                }
            }
        case 8 where recording == nil && pad == nil:
            if let color {
                Clip.text(color).write(to: .general)
                finish(nil, nil)
            }
        default: break
        }
    }
    override func rightMouseDown(with event: NSEvent) { finish(nil, nil) }
    var minimum: CGFloat { recording != nil || [.scroll, .mirror].contains(tool) ? 64 : 2 }
    var allowsTools: Bool {
        recording != nil || ([.area, .delay].contains(tool) && !SnowAir.shared.autoCopy && !SnowAir.shared.autoQuit)
    }
    func showToolbar() {
        toolbar?.removeFromSuperview()
        let bar = CaptureToolbar(
            width: bounds.width, liveArea: liveArea, recording: recording
        ) { [weak self] action in
            self?.selectTool(action)
        }
        addSubview(bar)
        let size = bar.frame.size
        let y =
            selection.maxY + size.height + 10 < bounds.height
            ? selection.maxY + 7 : max(4, selection.minY - size.height - 7)
        let align = Preferences.value("toolbarAlign")
        let left =
            align == "left"
            ? selection.minX : align == "right" ? selection.maxX - size.width : selection.midX - size.width / 2
        bar.frame = CGRect(
            x: max(0, min(bounds.width - size.width - 5, left)), y: y, width: size.width, height: size.height)
        toolbar = bar
        if let window { updatePointer(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
    private func annotate(_ brush: Brush) {
        guard let toolbar else { return }
        if let pad {
            if pad.model.brush != brush {
                pad.model.brush = brush
            } else if pad.model.marks.isEmpty {
                pad.removeFromSuperview()
                self.pad = nil
            } else {
                pad.model.brush = .move
            }
        } else {
            guard let image = display.output(selection, drawing: nil) else {
                NSSound.beep()
                return
            }
            let model = Drawing(image)
            model.width = min(16, max(1, prefs.double(forKey: "strokeWidth")))
            model.brush = brush
            let pad = Pad(model)
            pad.frame = selection
            addSubview(pad, positioned: .below, relativeTo: toolbar)
            self.pad = pad
        }
        toolbar.configureDrawing(pad?.model.brush, liveArea: liveArea)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
    private func selectTool(_ action: ShotAction) {
        switch action {
        case .startVideo:
            guard let recording, selection.width >= 64, selection.height >= 64 else { return }
            if recording.animated && Preferences.value("animationType") == "webp" && Movie.ffmpeg == nil {
                finish(nil, nil)
                showError("无法录制 WebP", "请安装 Homebrew FFmpeg 或选择 GIF / APNG。")
                return
            }
            finish(selection, nil, recording.animated ? .animate : .record)
            return
        case .speaker, .microphone, .animation:
            if action == .speaker { recording?.audio.toggle() }
            if action == .microphone { recording?.mic.toggle() }
            if action == .animation { recording?.animated.toggle() }
            if let recording { toolbar?.configureRecording(recording) }
            needsDisplay = true
            return
        case .annotate(let brush):
            annotate(brush)
            return
        case .undo:
            pad?.model.undo()
            pad?.needsDisplay = true
            return
        case .cancel:
            finish(nil, nil)
            return
        case .save, .copy: break
        case .tool(let chosen):
            if chosen == .record || chosen == .animate {
                recording = RecordingOptions(animated: chosen == .animate)
                trail.removeAll()
                showToolbar()
                needsDisplay = true
                return
            }
            finish(selection, nil, chosen)
            return
        }
        if let crop = display.output(selection, drawing: pad?.model) {
            let app = SnowAir.shared
            app.remember(crop)
            app.capture.rememberFrame(display, selection, crop: crop)
            prefs.set(NSStringFromRect(selection), forKey: "lastRect")
            prefs.set(Int(display.source.displayID), forKey: "lastDisplay")
            if prefs.bool(forKey: "rackAuto") { app.shelf.append(.image(crop)) }
            finish(nil, nil)
            if action == .save {
                save(crop)
            } else {
                copyImage(crop)
                if prefs.bool(forKey: "autoSave") {
                    do { _ = try writeImage(crop) } catch { showError("保存失败", error.localizedDescription) }
                }
            }
        } else {
            NSSound.beep()
        }
    }
    func updateCursor(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        updatePointer(at: p)
        if pad != nil { return }
        if let toolbar, toolbar.frame.contains(p) { return }
        cursor = p
        let pixel = display.pixels(CGRect(origin: p, size: CGSize(width: 1, height: 1)))
        if !pixel.isNull,
            let sample = Images.detachedCrop(
                display.snapshot, to: CGRect(origin: pixel.origin, size: CGSize(width: 1, height: 1)))
        {
            color = NSBitmapImageRep(cgImage: sample).colorAt(x: 0, y: 0)?.hex
        }
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) {
        updateCursor(event)
        guard tool.picksWindow else { return }
        let origin = display.source.frame.origin
        let p = convert(event.locationInWindow, from: nil)
        target = windows.first { $0.frame.contains(CGPoint(x: p.x + origin.x, y: p.y + origin.y)) }
        selection = target?.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds) ?? .zero
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard pad == nil else { return }
        if tool.picksWindow {
            mouseMoved(with: event)
            if let target { finish(selection, target) }
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        if toolbar != nil, let handle = handle(at: p) {
            resizeHandle = handle
            dragFrame = selection
            dragOrigin = p
        } else if toolbar != nil && selection.contains(p) {
            if event.clickCount == 2 {
                if recording != nil { selectTool(.startVideo) } else { finish(selection, nil) }
                return
            }
            dragOrigin = p
            dragFrame = selection
        } else {
            start = p
        }
        toolbar?.removeFromSuperview()
        toolbar = nil
        updatePointer(at: p)
    }
    override func mouseDragged(with event: NSEvent) {
        updateCursor(event)
        if let dragOrigin, let cursor {
            if let handle = resizeHandle {
                let r = dragFrame
                let left = [0, 6, 7].contains(handle) ? max(0, min(r.maxX - minimum, cursor.x.rounded())) : r.minX
                let right =
                    [2, 3, 4].contains(handle) ? min(bounds.width, max(r.minX + minimum, cursor.x.rounded())) : r.maxX
                let top = [0, 1, 2].contains(handle) ? max(0, min(r.maxY - minimum, cursor.y.rounded())) : r.minY
                let bottom =
                    [4, 5, 6].contains(handle) ? min(bounds.height, max(r.minY + minimum, cursor.y.rounded())) : r.maxY
                selection = CGRect(x: left, y: top, width: right - left, height: bottom - top)
                return
            }
            selection.origin.x = min(bounds.width - selection.width, max(0, dragFrame.minX + cursor.x - dragOrigin.x))
                .rounded()
            selection.origin.y = min(bounds.height - selection.height, max(0, dragFrame.minY + cursor.y - dragOrigin.y))
                .rounded()
            return
        }
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(start.x - end.x), height: abs(start.y - end.y)
        ).integral.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if dragOrigin != nil {
            dragOrigin = nil
            resizeHandle = nil
            showToolbar()
            needsDisplay = true
            return
        }
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        if selection.width >= minimum && selection.height >= minimum {
            if allowsTools { showToolbar() } else { finish(selection, nil) }
        } else {
            selection = .zero
            needsDisplay = true
            NSSound.beep()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let mask = NSBezierPath(rect: bounds)
        if !selection.isEmpty { mask.appendRect(selection) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.44).setFill()
        mask.fill()
        if !selection.isEmpty {
            NSColor.systemGreen.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 2
            border.stroke()
            if toolbar != nil && pad == nil {
                for point in handles {
                    let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                    NSColor.white.setFill()
                    dot.fill()
                    dot.stroke()
                }
            }
        }
        if let p = cursor, toolbar == nil {
            if prefs.bool(forKey: "guides") {
                NSColor.white.withAlphaComponent(0.65).setStroke()
                NSBezierPath.strokeLine(from: CGPoint(x: 0, y: p.y), to: CGPoint(x: bounds.width, y: p.y))
                NSBezierPath.strokeLine(from: CGPoint(x: p.x, y: 0), to: CGPoint(x: p.x, y: bounds.height))
            }
            if prefs.bool(forKey: "showLens"), let color, !tool.picksWindow {
                let x = p.x + 150 < bounds.width ? p.x + 18 : p.x - 140
                let y = p.y + 148 < bounds.height ? p.y + 18 : p.y - 140
                let box = CGRect(x: x, y: y, width: 120, height: 96)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: CGRect(x: x - 3, y: y - 3, width: 126, height: 125), xRadius: 5, yRadius: 5)
                    .fill()
                NSGraphicsContext.current?.imageInterpolation = .none
                let r = CGFloat(max(4, min(24, prefs.integer(forKey: "lensSize"))))
                let source = CGRect(x: p.x - r, y: bounds.height - p.y - 0.8 * r, width: 2 * r, height: 1.6 * r)
                image.draw(in: box, from: source, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                NSColor.systemRed.setStroke()
                NSBezierPath(rect: CGRect(x: x + 58, y: y + 46, width: 5, height: 5)).stroke()
                (color as NSString).draw(
                    at: CGPoint(x: x + 29, y: y + 99),
                    withAttributes: [
                        .foregroundColor: NSColor.white,
                        .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .medium),
                    ])
            }
        }
        let pixels = display.pixels(selection)
        let mode = recording.map {
            $0.animated
                ? (Preferences.value("animationType") == "png"
                    ? "APNG" : Preferences.value("animationType").uppercased()) : "MP4"
        }
        let prefix =
            trailIndex == 0 ? (mode.map { $0 + "  ·  " } ?? "") : "回溯 \(trailIndex)/\(trail.count)  ·  ↓ 返回  ·  "
        let text =
            (prefix + (pad.map { $0.model.brush.rawValue + "  ·  回车继续编辑  ·  " } ?? "")
            + (selection.isEmpty
                ? "\(tool.info.title)  ·  \(hint)  ·  Esc 取消" : "\(Int(pixels.width)) × \(Int(pixels.height))"))
            as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        let x =
            selection.isEmpty
            ? (bounds.width - size.width) / 2 : min(max(14, selection.minX), bounds.width - size.width - 16)
        var y = selection.isEmpty ? 76 : max(15, selection.minY - 34)
        if let toolbar,
            toolbar.frame.intersects(CGRect(x: x - 12, y: y - 7, width: size.width + 24, height: size.height + 14))
        {
            y = toolbar.frame.minY > 45 ? toolbar.frame.minY - 34 : min(bounds.height - 32, toolbar.frame.maxY + 14)
        }
        let box = CGRect(origin: CGPoint(x: x, y: y), size: size)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -12, dy: -7), xRadius: 8, yRadius: 8).fill()
        text.draw(in: box, withAttributes: attrs)
    }
}

final class Recorder: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var url: URL?
    private var completion: ((Result<URL, Error>) -> Void)?
    private var stopping = false
    private var running = false

    @MainActor func start(
        _ display: Display, rect: CGRect, url: URL, audio: Bool, mic: Bool, excluding windowIDs: Set<CGWindowID>,
        done: @escaping (Result<URL, Error>) -> Void
    ) async throws {
        self.url = url
        completion = done
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        let pixels = display.pixels(rect)
        let height = min(2160, max(720, CGFloat(prefs.integer(forKey: "videoLimit"))))
        let scale = min(1, height * 16 / 9 / pixels.width, height / pixels.height)
        config.width = Int(pixels.width * scale) / 2 * 2
        config.height = Int(pixels.height * scale) / 2 * 2
        config.minimumFrameInterval = CMTime(
            value: 1, timescale: CMTimeScale(max(1, min(60, prefs.integer(forKey: "fps")))))
        config.showsCursor = prefs.bool(forKey: "recordCursor")
        config.showMouseClicks = config.showsCursor && prefs.bool(forKey: "recordClicks")
        config.captureMicrophone = mic
        if mic, !Preferences.value("micID").isEmpty { config.microphoneCaptureDeviceID = Preferences.value("micID") }
        config.capturesAudio = audio
        let options = SCRecordingOutputConfiguration()
        options.outputURL = url
        options.outputFileType = .mp4
        options.videoCodecType = Preferences.value("videoCodec") == "hevc" ? .hevc : .h264
        let output = SCRecordingOutput(configuration: options, delegate: self)
        let filter = try await recordingFilter(for: display.source, excluding: windowIDs)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        self.output = output
        self.stream = stream
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        running = true
        if stopping { stop() }
    }

    // Refresh on each segment. A newly ordered window can take a moment to appear
    // in ScreenCaptureKit. Never start the stream with an unfiltered recording frame.
    @MainActor private func recordingFilter(for display: SCDisplay, excluding ids: Set<CGWindowID>) async throws
        -> SCContentFilter
    {
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(60)) }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let ignored = content.applications.filter { $0.ignored }
            // Exceptions invert the app rule. If SnowAir itself is excluded, its
            // controls are already hidden and must not be added back as exceptions.
            if ignored.contains(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
                return SCContentFilter(display: display, excludingApplications: ignored, exceptingWindows: [])
            }
            let controls = content.windows.filter { ids.contains($0.windowID) }
            if controls.count == ids.count {
                return ignored.isEmpty
                    ? SCContentFilter(display: display, excludingWindows: controls)
                    : SCContentFilter(display: display, excludingApplications: ignored, exceptingWindows: controls)
            }
        }
        throw Failure("未能从录制画面中排除选区边框和控制浮窗，请重新录制。")
    }

    @MainActor func stop() {
        stopping = true
        guard let stream, running else { return }
        running = false
        Task {
            do { try await stream.stopCapture() } catch { complete(error) }
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { complete(nil) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { complete(error) }
    func stream(_ stream: SCStream, didStopWithError error: Error) { complete(error) }

    private func complete(_ error: Error?) {
        DispatchQueue.main.async {
            guard let done = self.completion, let url = self.url else { return }
            self.completion = nil
            if error != nil { self.stop() }
            self.stream = nil
            self.output = nil
            done(error.map { .failure($0) } ?? .success(url))
        }
    }
}

extension SCRunningApplication {
    var ignored: Bool {
        let names = Preferences.value("ignoreApps").split(whereSeparator: { ",，\n".contains($0) }).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return names.contains(bundleIdentifier.lowercased()) || names.contains(applicationName.lowercased())
    }
}
