import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum Movie {
    static func join(_ clips: [URL], to url: URL) async throws {
        guard !clips.isEmpty else { throw Failure("没有可保存的视频片段。") }
        if clips.count == 1 {
            try FileManager.default.copyItem(at: clips[0], to: url)
            return
        }
        let composition = AVMutableComposition()
        var tracks = [AVMutableCompositionTrack]()
        var offset = CMTime.zero
        for clip in clips {
            let asset = AVURLAsset(url: clip)
            let duration = try await asset.load(.duration)
            let video = try await asset.loadTracks(withMediaType: .video)
            guard !video.isEmpty, duration.seconds > 0 else { throw Failure("录制片段为空。") }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            for (i, src) in (video + audio).enumerated() {
                if i >= tracks.count {
                    guard
                        let track = composition.addMutableTrack(
                            withMediaType: src.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { throw Failure("无法合并录制轨道。") }
                    tracks.append(track)
                }
                let range = try await src.load(.timeRange)
                try tracks[i].insertTimeRange(range, of: src, at: offset + range.start)
            }
            offset = offset + duration
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure("无法创建导出任务。")
        }
        try await export.export(to: url, as: .mp4)
    }
    static var ffmpeg: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }).map { URL(fileURLWithPath: $0) }
    }
    static func animation(_ input: URL, to url: URL, fps: Int, limit: Int) async throws {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, fps > 0 else { throw Failure("录像时长无效。") }
        let count = max(1, Int(ceil(duration * Double(fps))))
        if url.pathExtension == "webp" {
            guard let ffmpeg else { throw Failure("WebP 需要安装 Homebrew FFmpeg。") }
            let task = Process()
            task.executableURL = ffmpeg
            task.arguments = [
                "-nostdin", "-loglevel", "error", "-i", input.path, "-an", "-frames:v", String(count), "-vf",
                "fps=\(fps),scale=w='min(iw,\(limit))':h='min(ih,\(limit))':force_original_aspect_ratio=decrease",
                "-c:v", "libwebp_anim", "-loop", "0", url.path,
            ]
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw Failure("FFmpeg 导出 WebP 失败。") }
            return
        }
        let gif = url.pathExtension == "gif"
        let type: UTType = gif ? .gif : .png
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        generator.requestedTimeToleranceAfter = .zero
        let dict = gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
        let loop = gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount
        let delay = gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil) else {
            throw Failure("无法创建动图。")
        }
        CGImageDestinationSetProperties(dest, [dict: [loop: 0]] as CFDictionary)
        for i in 0..<count {
            try Task.checkCancellation()
            let (frame, _) = try await generator.image(at: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
            CGImageDestinationAddImage(dest, frame, [dict: [delay: 1 / Double(fps)]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw Failure("动图编码失败。") }
    }
}

struct RecordingOptions {
    var animated: Bool
    var audio = prefs.bool(forKey: "audio")
    var mic = prefs.bool(forKey: "mic")
}

@MainActor final class MovieSession {
    enum State { case starting, capturing, pausing, paused, ending, exporting, done }
    private var state = State.starting
    private let display: Display
    private let controls = RecordingControls()
    private let rect: CGRect
    private let format: String
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let fps = min(30, max(1, prefs.integer(forKey: "animationFPS")))
    private let limit = min(1920, max(240, prefs.integer(forKey: "animationLimit")))
    private let mic: Bool
    private let audio: Bool
    private var chunks = [URL]()
    private var recorder: Recorder?
    private var discard = false
    private(set) var copyResult = false
    private var callback: ((Result<URL, Error>) -> Void)?
    init(_ display: Display, rect: CGRect, options: RecordingOptions) {
        let animated = options.animated
        self.display = display
        self.rect = rect
        format =
            animated
            ? (["gif", "png", "webp"].contains(Preferences.value("animationType"))
                ? Preferences.value("animationType") : "gif") : "mp4"
        mic = !animated && options.mic
        audio = !animated && options.audio
    }
    func start(_ done: @escaping (Result<URL, Error>) -> Void) {
        callback = done
        Task {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if mic {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else {
                        throw Failure("麦克风未授权，请在系统设置中允许，或关闭录制麦克风。")
                    }
                }
                guard state == .starting else {
                    finish(.failure(CancellationError()))
                    return
                }
                controls.begin(display.screen, rect: rect)
                await nextPart()
            } catch { finish(.failure(error)) }
        }
    }
    private func nextPart() async {
        state = .starting
        let part = Recorder()
        recorder = part
        do {
            let url = directory.appendingPathComponent("part-\(chunks.count).mp4")
            try await part.start(
                display, rect: rect, url: url, audio: audio, mic: mic, excluding: controls.excludedWindowIDs
            ) {
                [weak self] result in
                self?.partEnded(result)
            }
            if state == .starting {
                state = .capturing
                controls.resume()
            }
        } catch { finish(.failure(error)) }
    }
    func pause() {
        switch state {
        case .capturing:
            state = .pausing
            recorder?.stop()
        case .paused:
            state = .starting
            SnowAir.shared.recordState("录制中")
            Task { if state == .starting { await nextPart() } else { export() } }
        default: NSSound.beep()
        }
    }
    func stop(discard: Bool = false, copy: Bool = false) {
        guard state != .exporting && state != .ending && state != .done else { return }
        self.discard = discard
        copyResult = copy
        let paused = state == .paused
        state = .ending
        if paused { export() } else { recorder?.stop() }
    }
    private func partEnded(_ result: Result<URL, Error>) {
        guard state != .done else { return }
        recorder = nil
        switch result {
        case .failure(let error): finish(.failure(error))
        case .success(let url):
            chunks.append(url)
            if state == .pausing {
                controls.paused()
                state = .paused
                SnowAir.shared.recordState("已暂停")
            } else {
                export()
            }
        }
    }
    private func export() {
        if discard {
            finish(.failure(CancellationError()))
            return
        }
        controls.close()
        state = .exporting
        SnowAir.shared.recordState("正在导出")
        Task {
            do {
                let joined = directory.appendingPathComponent("result.mp4")
                try await Movie.join(chunks, to: joined)
                let output = try outputURL(extension: format)
                if format == "mp4" {
                    try FileManager.default.moveItem(at: joined, to: output)
                } else {
                    let animation = directory.appendingPathComponent("animation." + format)
                    do {
                        try await Movie.animation(joined, to: animation, fps: fps, limit: limit)
                        try FileManager.default.moveItem(at: animation, to: output)
                    } catch {
                        let fallback = try outputURL(extension: "mp4")
                        try FileManager.default.moveItem(at: joined, to: fallback)
                        showError("动图生成失败，已保留 MP4", error.localizedDescription)
                        finish(.success(fallback))
                        return
                    }
                }
                finish(.success(output))
            } catch { finish(.failure(error)) }
        }
    }
    private func finish(_ result: Result<URL, Error>) {
        guard let callback else { return }
        self.callback = nil
        controls.close()
        state = .done
        if case .failure(let error) = result, !(error is CancellationError), !chunks.isEmpty && !discard {
            callback(.failure(Failure("\(error.localizedDescription)\n已保留临时片段：\(directory.path)")))
        } else {
            try? FileManager.default.removeItem(at: directory)
            callback(result)
        }
    }
}

extension SnowAir {
    func recordState(_ text: String) {
        recordingLabel = text
        refreshMenu()
    }
    @objc func cancelMovie() {
        let panel = NSAlert()
        panel.messageText = "放弃本次录制？"
        panel.addButton(withTitle: "保留")
        panel.addButton(withTitle: "放弃")
        if panel.runModal() == .alertSecondButtonReturn { capture.cancelRecording() }
    }
}

// ScreenCaptureKit selects in display-local points from the top left. AppKit windows
// use global points from the bottom left, including on displays with negative origins.
final class RecordingOutline: NSView {
    static func frame(for rect: CGRect, on screen: CGRect) -> CGRect {
        let area = CGRect(
            x: screen.minX + rect.minX, y: screen.maxY - rect.maxY,
            width: rect.width, height: rect.height)
        // Place the stroke outside the capture, moving it inside only at a screen edge.
        return area.insetBy(dx: -3, dy: -3).intersection(screen)
    }

    static func panel(frame: CGRect) -> NSPanel {
        let window = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.contentView = RecordingOutline(frame: CGRect(origin: .zero, size: frame.size))
        window.setFrame(frame, display: false)
        return window
    }

    var paused = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        NSColor.black.withAlphaComponent(0.55).setStroke()
        line.lineWidth = 3
        line.stroke()
        (paused ? NSColor.systemOrange : NSColor(srgbRed: 0.204, green: 0.78, blue: 0.35, alpha: 1)).setStroke()
        if paused { line.setLineDash([8, 4], count: 2, phase: 0) }
        line.lineWidth = 2
        line.stroke()
    }
}

struct RecordingBar: View {
    @ObservedObject var controls: RecordingControls
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "circle.grid.2x2.fill").foregroundStyle(.tertiary).padding(.horizontal, 5)
            Button {
                controls.draw(nil)
            } label: {
                EditorIcon("鼠标穿透", .move, selected: controls.brush == nil)
            }
            Divider().frame(height: 20)
            Button {
                SnowAir.shared.capture.togglePause()
            } label: {
                EditorIcon(controls.isPaused ? "继续录制" : "暂停录制", controls.isPaused ? .play : .pause, selected: true)
            }
            Text(controls.elapsed).monospacedDigit().fontWeight(.medium)
                .foregroundStyle(controls.isPaused ? Color.orange : .primary).frame(minWidth: 52)
            Divider().frame(height: 20)
            ForEach([Brush.rect, .arrow, .pen, .marker, .text, .number, .cover, .eraser], id: \.self) { brush in
                Button {
                    controls.draw(brush)
                } label: {
                    EditorIcon(brush.rawValue, brush.glyph, selected: controls.brush == brush)
                }
            }
            Button {
                controls.undo()
            } label: {
                EditorIcon("撤销标注", .undo)
            }
            Divider().frame(height: 20)
            Button {
                controls.hidePanel()
            } label: {
                EditorIcon("隐藏工具栏，改用菜单栏控制", symbol: "eye.slash")
            }
            Button {
                SnowAir.shared.capture.stopRecording()
            } label: {
                EditorIcon("停止并保存", .save)
            }
            Button {
                SnowAir.shared.cancelMovie()
            } label: {
                EditorIcon("放弃录制", .cancel)
            }
            Button {
                SnowAir.shared.capture.stopRecording(copy: true)
            } label: {
                EditorIcon("停止并复制文件", .confirm)
            }
        }.buttonStyle(.plain).padding(6).fixedSize()
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.primary.opacity(0.14)))
    }
}

@MainActor final class RecordingControls: NSObject, ObservableObject {
    private var outline: NSPanel?
    private var panel: NSPanel?
    private var spotlight: NSWindow?
    private var timer: Timer?
    private var tick: Timer?
    private var seconds = 0
    @Published private(set) var elapsed = "00:00"
    @Published private(set) var isPaused = false
    @Published private(set) var brush: Brush?
    private var ink: NSWindow?
    private var drawing: Drawing?
    private var area = CGRect.zero
    var excludedWindowIDs: Set<CGWindowID> {
        Set(
            [outline, panel].compactMap { window in
                guard let window, window.isVisible else { return nil }
                return CGWindowID(window.windowNumber)
            })
    }
    func begin(_ screen: NSScreen, rect: CGRect) {
        area = CGRect(
            x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let frame = RecordingOutline.frame(for: rect, on: screen.frame)
        let border = RecordingOutline.panel(frame: frame)
        border.orderFrontRegardless()
        outline = border
        if prefs.bool(forKey: "recordPanel") {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 48), styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.backgroundColor = .windowBackgroundColor
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            let bar = NSHostingView(rootView: RecordingBar(controls: self))
            p.backgroundColor = .clear
            p.isOpaque = false
            p.contentView = bar
            p.setContentSize(bar.fittingSize)
            let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            let x = max(visible.minX, min(frame.midX - p.frame.width / 2, visible.maxX - p.frame.width))
            let y: CGFloat
            if frame.minY - 8 - p.frame.height >= visible.minY {
                y = frame.minY - 8
            } else if frame.maxY + 8 + p.frame.height <= visible.maxY {
                y = frame.maxY + 8 + p.frame.height
            } else {
                y = visible.maxY
            }
            p.setFrameTopLeftPoint(CGPoint(x: x, y: y))
            p.orderFrontRegardless()
            panel = p
        }
        if prefs.bool(forKey: "recordHighlight") {
            let w = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 54, height: 54), styleMask: .borderless, backing: .buffered,
                defer: false)
            w.backgroundColor = .clear
            w.ignoresMouseEvents = true
            w.isOpaque = false
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.level = .floating
            w.contentView?.wantsLayer = true
            w.contentView?.layer?.cornerRadius = 27
            w.contentView?.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.38).cgColor
            w.contentView?.layer?.borderColor = NSColor.orange.cgColor
            w.contentView?.layer?.borderWidth = 1
            spotlight = w
        }
    }
    func resume() {
        (outline?.contentView as? RecordingOutline)?.paused = false
        isPaused = false
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seconds += 1
                self.elapsed = String(format: "%02d:%02d", self.seconds / 60, self.seconds % 60)
            }
        }
        if let spotlight {
            tick = Timer.scheduledTimer(withTimeInterval: 1 / 40, repeats: true) { [weak spotlight] _ in
                Task { @MainActor in
                    let p = NSEvent.mouseLocation
                    spotlight?.setFrameOrigin(CGPoint(x: p.x - 27, y: p.y - 27))
                }
            }
            spotlight.orderFrontRegardless()
        }
    }
    func paused() {
        (outline?.contentView as? RecordingOutline)?.paused = true
        isPaused = true
        timer?.invalidate()
        tick?.invalidate()
        spotlight?.orderOut(nil)
    }
    func close() {
        ink?.close()
        ink = nil
        drawing = nil
        brush = nil
        outline?.close()
        outline = nil
        paused()
        panel?.close()
        spotlight?.close()
        panel = nil
        spotlight = nil
    }
    func draw(_ next: Brush?) {
        guard let next, brush != next else {
            ink?.ignoresMouseEvents = true
            brush = nil
            return
        }
        if ink == nil {
            guard let canvas = Images.canvas(width: Int(area.width), height: Int(area.height)),
                let image = canvas.makeImage()
            else { return }
            let model = Drawing(image)
            model.live = true
            let overlay = Overlay(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
            overlay.backgroundColor = NSColor.black.withAlphaComponent(0.005)
            overlay.isOpaque = false
            overlay.hasShadow = false
            overlay.level = .floating
            overlay.isReleasedWhenClosed = false
            overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            overlay.contentView = NSHostingView(rootView: Surface(model: model))
            overlay.setFrame(area, display: true)
            overlay.orderFrontRegardless()
            ink = overlay
            drawing = model
        }
        ink?.ignoresMouseEvents = false
        drawing?.brush = next
        brush = next
    }
    func undo() { drawing?.undo() }
    func hidePanel() {
        draw(nil)
        panel?.orderOut(nil)
    }
}
