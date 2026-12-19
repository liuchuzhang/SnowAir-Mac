import AVFoundation
import AppKit
import ScreenCaptureKit

struct Display {
    let screen: NSScreen
    let source: SCDisplay
    let filter: SCContentFilter
    let snapshot: CGImage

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
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return Display(screen: screen, source: display, filter: filter, snapshot: image)
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@MainActor
final class Capture {
    private var overlays = [NSWindow]()
    private var cancel: (() -> Void)?
    private var recorder: Recorder?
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
                try await Task.sleep(for: .milliseconds(180))
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
                    let view = Selection(display, tool, windows: content.windows) { [weak self] rect, target in
                        self?.select(display, rect: rect, target: target, tool: tool)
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

    private func select(_ display: Display, rect: CGRect?, target: SCWindow?, tool: Tool) {
        guard !overlays.isEmpty else { return }
        overlays.forEach { $0.close() }
        overlays.removeAll()
        guard let rect else {
            reset(restore: true)
            return
        }
        if let target {
            Task {
                do {
                    let filter = SCContentFilter(desktopIndependentWindow: target)
                    let config = SCStreamConfiguration()
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    config.width = Int(target.frame.width * display.screen.backingScaleFactor)
                    config.height = Int(target.frame.height * display.screen.backingScaleFactor)
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    complete(image, tool)
                } catch { fail(error) }
            }
        } else if tool == .record {
            record(display, rect)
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
        } else if let image = Images.detachedCrop(display.snapshot, to: display.pixels(rect)) {
            complete(image, tool)
        } else {
            fail(Failure("选区无效，请重试。"))
        }
    }

    func finishScroll() { scroll?.finish() }
    func stopRecording() { recorder?.stop() }

    private func record(_ display: Display, _ rect: CGRect) {
        let recorder = Recorder()
        self.recorder = recorder
        app.recording = true
        app.refreshMenu()
        Task {
            do {
                let url = try outputURL(extension: "mp4")
                try await recorder.start(display, rect: rect, url: url, audio: app.audio) { [weak self] result in
                    guard let self, self.recorder != nil else { return }
                    self.endRecording()
                    switch result {
                    case .failure(let error): self.fail(error)
                    case .success(let url):
                        self.reset()
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            } catch {
                if self.recorder != nil {
                    endRecording()
                    fail(error)
                }
            }
        }
    }

    private func endRecording() {
        recorder = nil
        app.recording = false
        app.refreshMenu()
    }

    private func complete(_ image: CGImage, _ tool: Tool) {
        reset()
        app.receive(image, tool: tool)
    }

    private func fail(_ error: Error) {
        reset(restore: true)
        alert("未能完成捕捉", error.localizedDescription)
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
    private let image: NSImage
    private let display: Display
    private let tool: Tool
    private let done: (CGRect?, SCWindow?) -> Void
    private let windows: [SCWindow]
    private var start: CGPoint?
    private var selection: CGRect = .zero
    private var target: SCWindow?
    private var hint: String {
        switch tool {
        case .window: return "单击选择窗口"
        case .record: return "拖选后开始录屏 · 菜单栏停止"
        case .scroll: return "框选滚动内容，避开固定栏"
        default: return "拖动选择区域"
        }
    }

    init(_ display: Display, _ tool: Tool, windows: [SCWindow], done: @escaping (CGRect?, SCWindow?) -> Void) {
        self.display = display
        self.tool = tool
        self.done = done
        self.windows = windows.filter { $0.windowLayer == 0 && $0.frame.width > 20 && $0.frame.height > 20 }
        image = NSImage(cgImage: display.snapshot, size: display.screen.frame.size)
        super.init(frame: CGRect(origin: .zero, size: display.screen.frame.size))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { done(nil, nil) }
        if event.keyCode == 36 && tool != .window { done(bounds, nil) }
    }
    override func rightMouseDown(with event: NSEvent) { done(nil, nil) }

    override func mouseMoved(with event: NSEvent) {
        guard tool == .window else { return }
        let origin = display.source.frame.origin
        let p = convert(event.locationInWindow, from: nil)
        target = windows.first { $0.frame.contains(CGPoint(x: p.x + origin.x, y: p.y + origin.y)) }
        selection = target?.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds) ?? .zero
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if tool == .window {
            mouseMoved(with: event)
            if let target { done(selection, target) }
            return
        }
        start = convert(event.locationInWindow, from: nil)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(start.x - end.x), height: abs(start.y - end.y)
        ).integral.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        let minimum: CGFloat = tool == .scroll || tool == .record ? 64 : 2
        if selection.width >= minimum && selection.height >= minimum {
            done(selection, nil)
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
        }
        let pixels = display.pixels(selection)
        let text =
            (selection.isEmpty
            ? "\(tool.info.title)  ·  \(hint)  ·  Esc 取消" : "\(Int(pixels.width)) × \(Int(pixels.height))") as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        let x =
            selection.isEmpty
            ? (bounds.width - size.width) / 2 : min(max(14, selection.minX), bounds.width - size.width - 16)
        let y = selection.isEmpty ? 76 : max(15, selection.minY - 34)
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
        _ display: Display, rect: CGRect, url: URL, audio: Bool,
        done: @escaping (Result<URL, Error>) -> Void
    ) async throws {
        self.url = url
        completion = done
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        let pixels = display.pixels(rect)
        let scale = min(1, 3840 / pixels.width, 2160 / pixels.height)
        config.width = Int(pixels.width * scale) / 2 * 2
        config.height = Int(pixels.height * scale) / 2 * 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.capturesAudio = audio
        let options = SCRecordingOutputConfiguration()
        options.outputURL = url
        options.outputFileType = .mp4
        options.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: options, delegate: self)
        let stream = SCStream(filter: display.filter, configuration: config, delegate: self)
        self.output = output
        self.stream = stream
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        running = true
        if stopping { stop() }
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
