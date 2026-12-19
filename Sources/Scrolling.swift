import AppKit
import ScreenCaptureKit

// Compare narrow grayscale rows at their original vertical resolution.
struct RowSample {
    static let columns = 48
    let pixels: [UInt8]
    let height: Int

    init(_ image: CGImage) throws {
        height = image.height
        let width = Self.columns
        guard
            let context = CGContext(
                data: nil, width: width, height: image.height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else {
            throw Failure("无法分析滚动内容。")
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        pixels = Array(
            UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    func shift(to next: RowSample) -> Int? {
        guard height == next.height, height >= 24 else { return nil }
        let width = Self.columns
        func distance(_ dy: Int, rows: Int, stride: Int) -> Double {
            var difference = 0
            for step in 0..<rows {
                let y = (step + 1) * (height - dy) / (rows + 1)
                for x in Swift.stride(from: 2, to: width - 2, by: stride) {
                    difference += abs(Int(pixels[(y + dy) * width + x]) - Int(next.pixels[y * width + x]))
                }
            }
            return Double(difference) / Double(rows * ((width - 5) / stride + 1))
        }
        if distance(0, rows: 60, stride: 1) < 0.32 { return 0 }
        // Verify promising offsets at higher density to reject unrelated pages.
        let candidates = (1...(height * 3 / 4)).map { ($0, distance($0, rows: 16, stride: 4)) }
            .sorted { $0.1 < $1.1 }
        let best = candidates.prefix(12).map { ($0.0, distance($0.0, rows: min(128, height - $0.0), stride: 1)) }.min {
            $0.1 < $1.1
        }
        guard let best, best.1 < 2.4, best.1 < distance(0, rows: 64, stride: 1) * 0.48 else { return nil }
        return best.0
    }
}

@MainActor final class ScrollSession {
    private let screen: NSScreen
    private let source: SCDisplay
    private let config = SCStreamConfiguration()
    private let panel = NSPanel()
    private let label = NSTextField(labelWithString: "向下滚动，每次不超过半屏，稍停片刻")
    private var parts = [CGImage]()
    private var previous: RowSample?
    private var callback: ((Result<CGImage, Error>) -> Void)?
    private var worker: Task<Void, Never>?
    private var finishing = false
    private var paused = false
    private var automatic = false
    private var stationary = 0
    private lazy var pause = NSButton(title: "暂停", target: self, action: #selector(togglePause))
    private lazy var auto = NSButton(title: "自动滚动", target: self, action: #selector(toggleAuto))
    @objc func togglePause() {
        paused.toggle()
        pause.title = paused ? "继续" : "暂停"
        if paused { label.stringValue = "已暂停 · 不要滚出选区" }
    }
    @objc private func toggleAuto() {
        if !automatic && !AXIsProcessTrusted() {
            showError("自动滚动需要辅助功能权限", "请手动滚动，或在系统设置中允许辅助功能后重试。")
            return
        }
        automatic.toggle()
        stationary = 0
        auto.title = automatic ? "改为手动" : "自动滚动"
    }
    private func scrollDown() {
        let rect = config.sourceRect.offsetBy(dx: source.frame.minX, dy: source.frame.minY)
        guard
            let event = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -Int32(rect.height * 0.36),
                wheel2: 0, wheel3: 0)
        else { return }
        event.location = CGPoint(x: rect.midX, y: rect.midY)
        event.post(tap: .cghidEventTap)
    }

    init(_ display: Display, rect: CGRect) {
        screen = display.screen
        source = display.source
        config.sourceRect = rect
        config.showsCursor = false
        let size = display.pixels(rect)
        config.width = Int(size.width)
        config.height = Int(size.height)
    }

    func start(_ callback: @escaping (Result<CGImage, Error>) -> Void) {
        self.callback = callback
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        let finish = NSButton(title: "完成", target: self, action: #selector(finish))
        let stack = NSStackView(views: [label, auto, pause, cancel, finish])
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 13, bottom: 10, right: 13)
        panel.styleMask = [.nonactivatingPanel, .titled, .fullSizeContentView]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = stack
        panel.setContentSize(NSSize(width: 590, height: 50))
        panel.setFrameTopLeftPoint(CGPoint(x: screen.visibleFrame.midX - 295, y: screen.visibleFrame.maxY - 10))
        panel.orderFrontRegardless()
        worker = Task {
            do {
                // Resolve after ordering the panel in, including when SnowAir had no visible window before capture.
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let controls = content.windows.filter { $0.windowID == CGWindowID(panel.windowNumber) }
                let excluded = content.applications.filter {
                    $0.ignored || $0.processID == ProcessInfo.processInfo.processIdentifier
                }
                let filter =
                    excluded.isEmpty
                    ? SCContentFilter(display: source, excludingWindows: controls)
                    : SCContentFilter(display: source, excludingApplications: excluded, exceptingWindows: [])
                repeat {
                    if paused {
                        if finishing && !parts.isEmpty { break }
                        try await Task.sleep(for: .milliseconds(250))
                        continue
                    }
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    try Task.checkCancellation()
                    try append(image)
                    if finishing { break }
                    if automatic && !paused { scrollDown() }
                    try await Task.sleep(for: .milliseconds(550))
                } while true
                end(.success(try Images.combine(parts)))
            } catch { end(.failure(error)) }
        }
    }

    private func append(_ image: CGImage) throws {
        let sample = try RowSample(image)
        if let previous {
            guard let shift = previous.shift(to: sample) else {
                if automatic { toggleAuto() }
                label.stringValue = "重叠不足，请向上回滚一点 · 已取 \(parts.count) 段"
                return
            }
            guard shift > 0 else {
                if automatic {
                    stationary += 1
                    if stationary >= 3 {
                        toggleAuto()
                        paused = true
                        pause.title = "继续"
                        label.stringValue = "已到底部或画面静止"
                        return
                    }
                }
                label.stringValue = "已取 \(parts.count) 段 · 向下滚动半屏后稍停"
                return
            }
            stationary = 0
            let height = parts.reduce(shift) { $0 + $1.height }
            if height > 60000 || height * image.width > 64_000_000 {
                finishing = true
                return
            }
            guard
                let strip = Images.detachedCrop(
                    image, to: CGRect(x: 0, y: image.height - shift, width: image.width, height: shift))
            else { return }
            parts.append(strip)
        } else {
            guard let first = Images.detachedCrop(image, to: CGRect(origin: .zero, size: image.size)) else {
                throw Failure("选区过大，请重新选择。")
            }
            parts.append(first)
        }
        previous = sample
        label.stringValue = "已取 \(parts.count) 段 · 向下滚动半屏后稍停"
    }

    @objc func finish() {
        finishing = true
        if parts.isEmpty { paused = false }
        label.stringValue = "正在拼接…"
    }
    @objc private func cancel() {
        worker?.cancel()
        end(.failure(CancellationError()))
    }
    private func end(_ result: Result<CGImage, Error>) {
        guard let callback else { return }
        self.callback = nil
        panel.close()
        callback(result)
    }
}
