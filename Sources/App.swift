import Carbon.HIToolbox
import SwiftUI

enum Tool: Int, CaseIterable, Identifiable {
    case area, full, window, scroll, record, pin, board, ocr, translate, edit, clipboard
    var id: Int { rawValue }
    case again, delay, front, color, animate, pause, ink, mirror, screenText, quick, filePin, toggle, restore, studio,
        rack, collect, folder, trail, options, windowMirror
    var info: (title: String, icon: String, entry: String) {
        switch self {
        case .area: return ("区域截图", "viewfinder", "capture")
        case .full: return ("全屏截图", "macwindow", "full")
        case .window: return ("窗口截图", "macwindow.on.rectangle", "window")
        case .scroll: return ("滚动长截图", "arrow.up.and.down.square", "long")
        case .record: return ("屏幕录制", "record.circle", "video")
        case .pin: return ("置顶贴图", "pin", "pin")
        case .board: return ("演示白板", "scribble.variable", "demo")
        case .ocr: return ("识别文字", "text.viewfinder", "ocr")
        case .translate: return ("快捷翻译", "character.bubble", "translate")
        case .edit: return ("图片编辑", "photo.on.rectangle.angled", "edit")
        case .clipboard: return ("剪贴板", "clipboard", "clipboard")
        case .again: return ("重复截图", "repeat", "repeat")
        case .delay: return ("延时截图", "timer", "delay")
        case .front: return ("焦点窗口", "macwindow.badge.plus", "focus")
        case .color: return ("屏幕取色", "eyedropper", "color")
        case .animate: return ("动图录制", "photo.stack", "gif")
        case .pause: return ("暂停或继续", "pause.circle", "pause")
        case .ink: return ("屏幕标注", "pencil.and.outline", "ink")
        case .windowMirror: return ("窗口镜像", "macwindow.on.rectangle", "window-mirror")
        case .mirror: return ("屏幕镜像", "rectangle.on.rectangle", "mirror")
        case .screenText: return ("划区翻译", "character.bubble.fill", "screen-translate")
        case .quick: return ("快速贴屏", "pin.square", "quick")
        case .filePin: return ("文件贴屏", "doc.badge.plus", "file")
        case .toggle: return ("显示或隐藏贴图", "eye.slash", "toggle")
        case .restore: return ("恢复贴图", "arrow.counterclockwise", "restore")
        case .studio: return ("拼图与文档", "square.grid.3x3", "studio")
        case .rack: return ("轻雪晾衣架", "tray.2", "rack")
        case .collect: return ("快速上绳", "tray.and.arrow.down", "collect")
        case .folder: return ("打开保存目录", "folder", "folder")
        case .trail: return ("历史记录", "clock.arrow.circlepath", "history")
        case .options: return ("偏好设置", "gearshape", "settings")
        }
    }
}

enum Page: String, CaseIterable {
    case home = "工具箱"
    case more = "扩展工具"
    case studio = "拼图与文档"
    case rack = "轻雪晾衣架"
    case history = "截图历史"
    case clipboard = "剪贴板"
    case settings = "偏好设置"
    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .more: return "square.grid.3x3"
        case .studio: return "rectangle.split.3x1"
        case .rack: return "tray.2"
        case .history: return "clock.arrow.circlepath"
        case .clipboard: return "clipboard"
        case .settings: return "slider.horizontal.3"
        }
    }
}

final class HotKeys {
    private var refs = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var hotkey = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkey)
                        == noErr,
                    hotkey.signature == 0x534E_4152, let tool = Tool(rawValue: Int(hotkey.id))
                else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async { SnowAir.shared.run(tool) }
                return noErr
            }, 1, &type, nil, &handler)
    }

    func register(_ enabled: Bool) -> Set<Tool> {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        var active = Set<Tool>()
        if enabled {
            for tool in Tool.allCases {
                guard let (key, modifiers) = tool.binding else { continue }
                var ref: EventHotKeyRef?
                let id = EventHotKeyID(signature: 0x534E_4152, id: UInt32(tool.id))
                if RegisterEventHotKey(
                    key, modifiers,
                    id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref
                {
                    refs.append(ref)
                    active.insert(tool)
                }
            }
        }
        return active
    }
}

@MainActor
final class SnowAir: NSObject, NSApplicationDelegate, ObservableObject {
    static let shared = SnowAir()
    private var status: NSStatusItem!
    private lazy var keys = HotKeys()
    private var center: NSWindow?
    var windows = [ObjectIdentifier: NSWindow]()
    private var statusMenu = NSMenu()
    var keySettings = false
    let shelf = Shelf()
    let gestures = GestureMonitor()
    let archive = Archive()
    var autoQuit = false
    var pinDate = Date()
    @Published var lastPins = [CGImage]() { didSet { archive.changed(self) } }
    let clipboard = ClipStore()
    let capture = Capture()
    @Published var translations = [TranslationEntry]()
    @Published var page = Page.home
    @Published var history = [Shot]() {
        didSet {
            capture.trail.prune(Set(history.map(\.id)))
            archive.changed(self)
        }
    }
    @Published var active = Set<Tool>()
    @Published var permission = false
    var recordingLabel = "录制中"
    @Published var recording = false
    @Published var scrolling = false
    @Published var folder =
        UserDefaults.standard.url(forKey: "folder")
        ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("SnowAir")
    @Published var theme = UserDefaults.standard.integer(forKey: "theme") {
        didSet {
            UserDefaults.standard.set(theme, forKey: "theme")
            applyTheme()
        }
    }
    @Published var shortcuts = !UserDefaults.standard.bool(forKey: "keysOff") {
        didSet {
            UserDefaults.standard.set(!shortcuts, forKey: "keysOff")
            refreshKeys()
        }
    }
    @Published var autoCopy = UserDefaults.standard.bool(forKey: "autoCopy") {
        didSet { UserDefaults.standard.set(autoCopy, forKey: "autoCopy") }
    }
    @Published var audio = UserDefaults.standard.bool(forKey: "audio") {
        didSet { UserDefaults.standard.set(audio, forKey: "audio") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.register()
        if CommandLine.arguments.contains("--reset") {
            try? Preferences.apply(Preferences.defaults)
            theme = 0
            autoCopy = false
            audio = false
            prefs.removeObject(forKey: "keysOff")
        }
        autoQuit = CommandLine.arguments.contains("--auto-quit=true")
        applyTheme()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        installEditMenu()
        if CommandLine.arguments.contains("--reset") { shortcuts = true }
        refreshKeys()
        gestures.start()
        shelf.configureHover()
        archive.restore(self)
        clipboard.startIfEnabled()
        permission = CGPreflightScreenCaptureAccess()
        let entry = CommandLine.arguments.first { $0.hasPrefix("--enter=") }
        if let tool = Tool.allCases.first(where: { "--enter=" + $0.info.entry == entry }) {
            run(tool)
        } else if entry != "--enter=tray" && !prefs.bool(forKey: "idle") {
            show(.home)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show(.home)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { archive.flush(self) }

    func applicationDidBecomeActive(_ notification: Notification) {
        permission = CGPreflightScreenCaptureAccess()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recording {
            showError("正在录制屏幕", "请先从菜单栏停止录制，等视频保存后再退出。")
            return .terminateCancel
        }
        return .terminateNow
    }

    private func installEditMenu() {
        let bar = NSMenu()
        let main = NSMenu()
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = main
        main.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "退出轻雪", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        for (name, selector, key) in [
            ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
            ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }

    func applyTheme() {
        NSApp.appearance = theme == 1 ? NSAppearance(named: .aqua) : theme == 2 ? NSAppearance(named: .darkAqua) : nil
    }

    func refreshKeys() {
        active = keys.register(shortcuts)
        refreshMenu()
    }

    func refreshMenu() {
        let menu = NSMenu()
        let image =
            recording ? NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "停止录制") : snowLogo()
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = !recording && Preferences.value("trayTint") != "green"
        status.button?.image = image
        status.button?.contentTintColor = recording ? .systemRed : nil
        status.button?.title = recording ? " " + recordingLabel : scrolling ? " 长截图" : ""
        status.button?.toolTip = "SnowAir 轻雪"
        menu.addItem(withTitle: "打开轻雪", action: #selector(openHome), keyEquivalent: "").target = self
        menu.addItem(.separator())
        if recording && recordingLabel != "正在导出" {
            menu.addItem(withTitle: "取消录制…", action: #selector(cancelMovie), keyEquivalent: "").target = self
        }
        let more = NSMenu()
        for tool in Tool.allCases {
            let name = tool == .record && recording ? "停止录制" : tool == .scroll && scrolling ? "完成长截图" : tool.info.title
            let parent = tool.primary || (tool == .pause && recording) ? menu : more
            let item = parent.addItem(
                withTitle: name + (active.contains(tool) ? "    " + tool.shortcut : ""), action: #selector(choose(_:)),
                keyEquivalent: "")
            item.target = self
            item.tag = tool.id
            item.image = NSImage(systemSymbolName: tool.info.icon, accessibilityDescription: name)
            if [.scroll, .board].contains(tool) { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "扩展工具", action: nil, keyEquivalent: "").submenu = more
        menu.addItem(withTitle: "截图历史", action: #selector(openHistory), keyEquivalent: "").target = self
        menu.addItem(withTitle: "偏好设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "退出轻雪", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusMenu = menu
        status.button?.target = self
        status.button?.action = #selector(statusClick)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    @objc func statusClick() {
        guard let button = status.button else { return }
        if NSApp.currentEvent?.type == .leftMouseUp && !recording && !scrolling {
            if Preferences.value("trayClick") == "area" {
                run(.area)
                return
            }
            if Preferences.value("trayClick") == "home" {
                show(.home)
                return
            }
        }
        statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    @objc private func openHome() { show(.home) }
    @objc private func openSettings() { show(.settings) }
    @objc private func openHistory() { show(.history) }
    @objc private func choose(_ item: NSMenuItem) {
        if let tool = Tool(rawValue: item.tag) { run(tool) }
    }

    func show(_ target: Page) {
        if target == .studio {
            studio()
            return
        }
        if target == .rack {
            shelf.toggle()
            return
        }
        page = target
        if center == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 890, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.title = "SnowAir 轻雪"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Hub(app: self).ignoresSafeArea())
            window.center()
            center = window
        }
        NSApp.activate()
        center?.makeKeyAndOrderFront(nil)
    }

    func present(_ window: NSWindow, activate: Bool = true) {
        let id = ObjectIdentifier(window)
        windows[id] = window
        window.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(closed(_:)), name: NSWindow.willCloseNotification, object: window)
        if activate {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    @objc private func closed(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: note.name, object: window)
        (window.contentView as? PinView)?.closeEffects()
        windows.removeValue(forKey: ObjectIdentifier(window))
    }

    func run(_ tool: Tool) {
        switch tool {
        case .clipboard:
            if prefs.bool(forKey: "clipboardPopup") { clipboard.togglePanel() } else { show(.clipboard) }
        case .rack: shelf.toggle()
        case .studio: studio()
        case .collect:
            if let clip = Clip.read(.general) {
                shelf.append(clip)
                shelf.show()
            } else {
                NSSound.beep()
            }
        case .filePin: pinFiles()
        case .quick:
            guard let clip = Clip.read(.general) else {
                showError("快速贴屏", "请先复制图片、文字或文件。")
                return
            }
            pinClip(clip)
        case .toggle: togglePins()
        case .restore: restorePins()
        case .options: show(.settings)
        case .trail: show(.history)
        case .ink: InkController.shared.toggle()
        case .color: sampleColor()
        case .folder:
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            } catch { showError("无法打开目录", error.localizedDescription) }
        case .pause: capture.togglePause()
        case .animate where recording: capture.stopRecording()
        case .animate where Preferences.value("animationType") == "webp" && Movie.ffmpeg == nil:
            showError("无法录制 WebP", "请先安装 Homebrew FFmpeg，或在偏好设置中选择 GIF 或 APNG。")
        case .board: openBoard()
        case .edit: importImages()
        case .translate: showText(NSPasteboard.general.string(forType: .string) ?? "", translate: true)
        case .record where recording: capture.stopRecording()
        case .scroll where scrolling: capture.finishScroll()
        default:
            guard !capture.busy else {
                NSSound.beep()
                return
            }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                permissionHelp()
                return
            }
            permission = true
            let restore = center?.isVisible == true
            center?.orderOut(nil)
            capture.begin(tool) { [weak self] in
                if restore { self?.center?.makeKeyAndOrderFront(nil) }
            }
        }
    }

    func checkPermission() {
        permission = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        if !permission { permissionHelp() }
    }

    private func permissionHelp() {
        let panel = NSAlert()
        panel.messageText = "允许轻雪访问屏幕"
        panel.informativeText = "在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中打开 SnowAir。若系统提示，请退出轻雪并重新打开。"
        panel.addButton(withTitle: "打开系统设置")
        panel.addButton(withTitle: "稍后")
        NSApp.activate()
        if panel.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    func receive(_ image: CGImage, tool: Tool, drawing: Drawing? = nil) {
        if prefs.bool(forKey: "rackAuto") { shelf.append(.image(image)) }
        remember(image)
        var file: URL?
        if prefs.bool(forKey: "autoSave") || (autoCopy && prefs.bool(forKey: "autoFile")) {
            do { file = try writeImage(image) } catch { showError("自动保存失败", error.localizedDescription) }
        }
        switch tool {
        case .screenText: showText("", translate: true, image: image)
        case .ocr: recognize(image)
        case .pin: pin(image)
        default:
            if autoCopy || autoQuit {
                if let file, prefs.bool(forKey: "autoFile") {
                    Clip.files([file]).write(to: .general)
                } else {
                    copyImage(image)
                }
                if autoQuit { NSApp.terminate(nil) }
            } else {
                if let drawing { edit(drawing) } else { edit(image) }
            }
        }
    }

    func remember(_ image: CGImage) {
        if prefs.object(forKey: "shotLimit") != nil && prefs.integer(forKey: "shotLimit") == 0 { return }
        if history.first?.image === image { return }
        history.insert(Shot(image: image), at: 0)
        var bytes = 0
        history = Array(
            history.prefix(max(1, prefs.object(forKey: "shotLimit") as? Int ?? 20)).prefix {
                bytes += $0.image.bytesPerRow * $0.image.height
                return bytes <= 180_000_000 || $0.id == history.first?.id
            })
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            UserDefaults.standard.set(url, forKey: "folder")
        }
    }
}

func snowLogo() -> NSImage? {
    let url =
        Bundle.main.url(forResource: "SnowAir", withExtension: "svg") ?? URL(fileURLWithPath: "Resources/SnowAir.svg")
    return NSImage(contentsOf: url)
}

@MainActor func showError(_ title: String, _ message: String) {
    let panel = NSAlert()
    panel.messageText = title
    panel.informativeText = message
    NSApp.activate()
    panel.runModal()
}

#if !TESTING
    @main
    enum Main {
        @MainActor static func main() {
            let app = NSApplication.shared
            app.delegate = SnowAir.shared
            app.setActivationPolicy(.accessory)
            app.run()
        }
    }
#endif
