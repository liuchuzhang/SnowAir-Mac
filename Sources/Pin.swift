import AudioToolbox
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

extension SnowAir {
    var pins: [NSWindow] { windows.values.filter { $0.contentView is PinView } }
    func togglePins() {
        let visible = pins.contains(where: \.isVisible)
        for w in pins { if visible { w.orderOut(nil) } else { w.orderFrontRegardless() } }
    }
    func restorePins() {
        for w in pins {
            w.ignoresMouseEvents = false
            w.orderFrontRegardless()
        }
        let current = pins.compactMap { ($0.contentView as? PinView)?.image }
        for (index, image) in lastPins.reversed().enumerated() where !current.contains(where: { $0 === image }) {
            if let w = pin(image, mirror: true).window {
                w.setFrameOrigin(CGPoint(x: w.frame.minX + CGFloat(index) * 20, y: w.frame.minY - CGFloat(index) * 20))
            }
        }
    }
    func pinFiles() {
        NSApp.activate()
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = true
        if chooser.runModal() == .OK {
            for url in chooser.urls { pinClip(.files([url])) }
        }
    }
    func pinClip(_ clip: Clip) {
        if prefs.bool(forKey: "rackPin") { shelf.append(clip) }
        if case .files(let files) = clip, let url = files.first, files.count == 1,
            let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        {
            pin(image, source: clip)
        } else if let image = clip.thumbnail {
            pin(image, source: clip)
        }
    }
    func sampleColor() {
        NSColorSampler().show { value in
            if let hex = value?.hex { Clip.text(hex).write(to: .general) }
        }
    }
}

extension NSColor {
    var hex: String? {
        guard let color = usingColorSpace(.sRGB) else { return nil }
        let values = [color.redComponent, color.greenComponent, color.blueComponent].map {
            Int((max(0, min($0, 1)) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", values[0], values[1], values[2])
    }
}
final class PinView: NSView {
    var image: CGImage
    private var preview: NSImage
    private var source: Clip?
    private var locked = false
    private var border = prefs.bool(forKey: "pinBorder")
    private var original: NSRect?
    private var stream: Task<Void, Never>?
    private var focus: NSWindow?
    init(_ image: CGImage, source: Clip?) {
        self.image = image
        self.source = source
        preview = image.native
        super.init(frame: .zero)
        toolTip = "滚轮缩放 · 右键更多 · 双击切换或关闭"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { closeEffects() }
    }
    func closeEffects() {
        stream?.cancel()
        stream = nil
        focus?.orderOut(nil)
        focus = nil
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ name: String, _ tag: Int, _ active: Bool = false) {
            let item = menu.addItem(withTitle: name, action: #selector(action(_:)), keyEquivalent: "")
            item.tag = tag
            item.state = active ? .on : .off
            item.target = self
        }
        add("复制图片", 0)
        if source != nil { add("复制原内容", 1) }
        if case .files = source {
            add("打开文件", 2)
            add("在访达显示", 3)
        }
        add("保存", 4)
        add("另存为…", 5)
        add("编辑贴图", 6)
        add("导入拼图", 7)
        add("识别文字", 8)
        add("加入晾衣架", 9)
        menu.addItem(.separator())
        for (i, t) in Transform.allCases.enumerated() { add(t.rawValue, 10 + i) }
        add("缩略模式", 14, original != nil)
        add("专注模式", 15, focus != nil)
        add("窗口置顶", 16, window?.level == .floating)
        add("锁定位置", 17, locked)
        add("显示边框", 18, border)
        add("鼠标穿透（在扩展工具中恢复贴图）", 19)
        let alpha = NSMenu()
        for i in [25, 50, 75, 100] {
            let item = alpha.addItem(withTitle: "\(i)%", action: #selector(action(_:)), keyEquivalent: "")
            item.tag = 100 + i
            item.target = self
        }
        menu.addItem(withTitle: "不透明度", action: nil, keyEquivalent: "").submenu = alpha
        if stream != nil { add("冻结当前画面", 20) }
        add("关闭贴图", 21)
        return menu
    }
    @objc func action(_ sender: NSMenuItem) {
        guard let window else { return }
        let app = SnowAir.shared
        switch sender.tag {
        case 0: copyImage(image)
        case 1: source?.write(to: .general)
        case 2: if case .files(let urls) = source, let url = urls.first { NSWorkspace.shared.open(url) }
        case 3: if case .files(let urls) = source { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        case 4: save(image)
        case 5: exportPages([image], format: "png")
        case 6: app.edit(image, replacing: self)
        case 7: app.studio([image])
        case 8: app.recognize(image)
        case 9: app.shelf.append(source ?? .image(image))
        case 10...13: replace(Transform.allCases[sender.tag - 10].apply(image))
        case 14: thumbnail()
        case 15:
            if let focus {
                focus.orderOut(nil)
                self.focus = nil
            } else if let screen = window.screen {
                let shade = NSWindow(
                    contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                shade.backgroundColor = .black
                shade.alphaValue = 0.66
                shade.isReleasedWhenClosed = false
                shade.level = window.level
                shade.ignoresMouseEvents = true
                shade.order(.below, relativeTo: window.windowNumber)
                focus = shade
            }
        case 16: window.level = window.level == .floating ? .normal : .floating
        case 17:
            locked.toggle()
            window.isMovable = !locked
        case 18:
            border.toggle()
            needsDisplay = true
        case 19: window.ignoresMouseEvents = true
        case 20:
            stream?.cancel()
            stream = nil
        case 21: window.close()
        default: window.alphaValue = CGFloat(sender.tag - 100) / 100
        }
    }
    func replace(_ next: CGImage) {
        stream?.cancel()
        stream = nil
        image = next
        preview = image.native
        if let window {
            let factor = min(window.frame.width / image.size.width, window.frame.height / image.size.height)
            window.contentAspectRatio = next.size
            window.setContentSize(CGSize(width: image.size.width * factor, height: image.size.height * factor))
        }
        needsDisplay = true
    }
    func mirror(_ display: SCDisplay, rect: CGRect, target: SCWindow? = nil) {
        guard let number = window?.windowNumber else { return }
        stream = Task { [weak self] in
            do {
                let config = SCStreamConfiguration()
                let filter: SCContentFilter
                if let target {
                    filter = SCContentFilter(desktopIndependentWindow: target)
                    config.ignoreShadowsSingleWindow = true
                    config.preservesAspectRatio = true
                } else {
                    let content = try await SCShareableContent.excludingDesktopWindows(
                        false, onScreenWindowsOnly: false)
                    let excluded = content.windows.filter {
                        $0.windowID == CGWindowID(number) || $0.owningApplication?.ignored == true
                    }
                    guard excluded.contains(where: { $0.windowID == CGWindowID(number) }) else {
                        throw Failure("未能排除镜像窗口，请重新框选。")
                    }
                    let ignored = content.applications.filter {
                        $0.ignored || $0.processID == ProcessInfo.processInfo.processIdentifier
                    }
                    filter =
                        ignored.contains(where: { $0.processID == ProcessInfo.processInfo.processIdentifier })
                        ? SCContentFilter(display: display, excludingApplications: ignored, exceptingWindows: [])
                        : SCContentFilter(display: display, excludingWindows: excluded)
                    config.sourceRect = rect
                }
                config.showsCursor = true
                let scale = min(2, 1600 / max(rect.width, rect.height))
                config.width = max(1, Int(rect.width * scale))
                config.height = max(1, Int(rect.height * scale))
                while !Task.isCancelled && self?.window != nil {
                    if self?.window?.isVisible == true {
                        let frame = try await SCScreenshotManager.captureImage(
                            contentFilter: filter, configuration: config)
                        try Task.checkCancellation()
                        self?.image = frame
                        self?.preview = frame.native
                        self?.needsDisplay = true
                    }
                    try await Task.sleep(for: .milliseconds(120))
                }
            } catch { if !Task.isCancelled { showError("镜像已停止", error.localizedDescription) } }
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(prefs.integer(forKey: "pinRadius"))
        let width = CGFloat(max(1, prefs.integer(forKey: "pinWidth")))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
        preview.draw(in: bounds)
        if border {
            let colors: [String: NSColor] = [
                "green": .systemGreen, "blue": .systemBlue, "white": .white, "black": .black,
            ]
            (colors[Preferences.value("pinColor")] ?? .systemGreen).setStroke()
            let path = NSBezierPath(
                roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
            path.lineWidth = width
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    func thumbnail() {
        guard let window else { return }
        if let original {
            window.setFrame(original, display: true)
            self.original = nil
        } else {
            let f = window.frame
            let factor = 120 / max(f.width, f.height)
            original = f
            window.setFrame(
                CGRect(x: f.minX, y: f.minY, width: f.width * factor, height: f.height * factor), display: true)
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if prefs.bool(forKey: "doubleMini") { thumbnail() } else { window?.close() }
        } else if !locked {
            window?.performDrag(with: event)
        }
    }
    override func scrollWheel(with event: NSEvent) {
        guard let window, !locked, event.scrollingDeltaY != 0 else { return }
        let mode = Preferences.value("pinWheel")
        let f = window.frame
        let factor: CGFloat = event.scrollingDeltaY > 0 ? 1.07 : 1 / 1.07
        if mode == "alpha" || event.modifierFlags.contains(.option) {
            window.alphaValue = max(0.15, min(1, window.alphaValue * factor))
            return
        }
        let w = f.width * factor
        let h = f.height * factor
        let p = mode == "center" ? CGPoint(x: f.width / 2, y: f.height / 2) : event.locationInWindow
        if max(w, h) >= 60 && max(w, h) < 6000 {
            window.setFrame(
                CGRect(x: f.minX + p.x * (1 - factor), y: f.minY + p.y * (1 - factor), width: w, height: h),
                display: true)
        }
    }
}

enum DeviceVolume {
    static func level(_ initial: Float32, up: Bool) -> Float32 {
        max(0, min(1, initial + (up ? 0.0625 : -0.0625)))
    }

    static func adjust(up: Bool) throws {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
                == noErr
        else { throw Failure("找不到当前音频输出设备。") }
        address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var volume: Float32 = 0
        size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr
        else { throw Failure("设备不支持系统音量控制。") }
        volume = level(volume, up: up)
        guard AudioObjectSetPropertyData(device, &address, 0, nil, size, &volume) == noErr
        else { throw Failure("无法调整此设备的音量。") }
    }
}

@MainActor final class GestureMonitor {
    var monitor: Any?
    func start() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard ["leftAction", "rightAction", "scrollAction"].contains(where: { Preferences.value($0) != "无" }) else {
            return
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            event in
            let value = event.modifierFlags.intersection([.option, .control, .command, .shift])
            let required: NSEvent.ModifierFlags = Preferences.value("gestureModifier") == "⌃" ? .control : .option
            guard value == required, event.buttonNumber <= 2 else { return }
            let action = Preferences.value(
                event.type == .leftMouseDown
                    ? "leftAction" : event.type == .rightMouseDown ? "rightAction" : "scrollAction")
            if let tool = Tool.allCases.first(where: { $0.info.entry == action }) {
                DispatchQueue.main.async { SnowAir.shared.run(tool) }
            } else if action == "volume+" || action == "volume-" {
                do { try DeviceVolume.adjust(up: action == "volume+") } catch {
                    showError("超级动作", error.localizedDescription)
                }
            } else if action == "launch", let id = prefs.string(forKey: "gestureAppID"),
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            {
                NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                    if let error { DispatchQueue.main.async { showError("打开失败", error.localizedDescription) } }
                }
            }
        }
    }
}
struct GestureOptions: View {
    @AppStorage("gestureAppID") var appID = ""
    @AppStorage("gestureModifier") var modifier = "⌥"
    @AppStorage("leftAction") var left = "无"
    @AppStorage("rightAction") var right = "无"
    @AppStorage("scrollAction") var middle = "无"
    var body: some View {
        Section("超级动作 · 保留原有鼠标点击") {
            Picker("修饰键", selection: $modifier) {
                Text("Option").tag("⌥")
                Text("Control").tag("⌃")
            }
            chooser("左键", $left)
            chooser("右键", $right)
            chooser("中键", $middle)
            if [left, right, middle].contains("launch") {
                Button("选择应用…") {
                    let dialog = NSOpenPanel()
                    dialog.allowedContentTypes = [.applicationBundle]
                    dialog.directoryURL = URL(fileURLWithPath: "/Applications")
                    dialog.canChooseDirectories = false
                    if dialog.runModal() == .OK, let url = dialog.url, let id = Bundle(url: url)?.bundleIdentifier {
                        appID = id
                    }
                }
                Text(appID.isEmpty ? "请先指定一个应用" : appID).foregroundStyle(.secondary)
            }
        }
    }
    func chooser(_ name: String, _ selection: Binding<String>) -> some View {
        Picker(name, selection: selection) {
            Text("无").tag("无")
            Text("调高音量").tag("volume+")
            Text("调低音量").tag("volume-")
            Text("打开指定应用").tag("launch")
            Divider()
            ForEach(Tool.allCases) { tool in Text(tool.info.title).tag(tool.info.entry) }
        }.onChange(of: selection.wrappedValue) { SnowAir.shared.gestures.start() }
    }
}
