import Carbon.HIToolbox
import SwiftUI

enum Tool: Int, CaseIterable, Identifiable {
    case area, full, window, scroll, record, pin, board, ocr, translate, edit, clipboard
    var id: Int { rawValue }
    var info: (title: String, icon: String, key: String, code: Int, entry: String) {
        switch self {
        case .area: return ("区域截图", "viewfinder", "A", kVK_ANSI_A, "capture")
        case .full: return ("全屏截图", "macwindow", "F", kVK_ANSI_F, "full")
        case .window: return ("窗口截图", "macwindow.on.rectangle", "W", kVK_ANSI_W, "window")
        case .scroll: return ("滚动长截图", "arrow.up.and.down.square", "L", kVK_ANSI_L, "long")
        case .record: return ("屏幕录制", "record.circle", "R", kVK_ANSI_R, "video")
        case .pin: return ("置顶贴图", "pin", "P", kVK_ANSI_P, "pin")
        case .board: return ("演示白板", "scribble.variable", "B", kVK_ANSI_B, "demo")
        case .ocr: return ("识别文字", "text.viewfinder", "O", kVK_ANSI_O, "ocr")
        case .translate: return ("快捷翻译", "character.bubble", "T", kVK_ANSI_T, "translate")
        case .edit: return ("图片编辑", "photo.on.rectangle.angled", "E", kVK_ANSI_E, "edit")
        case .clipboard: return ("剪贴板", "clipboard", "V", kVK_ANSI_V, "clipboard")
        }
    }
    var shortcut: String { "⌃⌥" + info.key }
}

enum Page: String, CaseIterable {
    case home = "工具箱"
    case history = "截图历史"
    case clipboard = "剪贴板"
    case settings = "偏好设置"
    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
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
                var ref: EventHotKeyRef?
                let id = EventHotKeyID(signature: 0x534E_4152, id: UInt32(tool.id))
                if RegisterEventHotKey(
                    UInt32(tool.info.code), UInt32(controlKey | optionKey),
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
    private var windows = [ObjectIdentifier: NSWindow]()
    let clipboard = ClipStore()
    let capture = Capture()
    @Published var page = Page.home
    @Published var history = [Shot]()
    @Published var active = Set<Tool>()
    @Published var permission = false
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
        applyTheme()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        installEditMenu()
        refreshKeys()
        clipboard.startIfEnabled()
        permission = CGPreflightScreenCaptureAccess()
        let entry = CommandLine.arguments.first { $0.hasPrefix("--enter=") }
        if let tool = Tool.allCases.first(where: { "--enter=" + $0.info.entry == entry }) {
            run(tool)
        } else if entry != "--enter=tray" {
            show(.home)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show(.home)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        permission = CGPreflightScreenCaptureAccess()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recording {
            alert("正在录制屏幕", "请先从菜单栏停止录制，等视频保存后再退出。")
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
        image?.isTemplate = !recording
        status.button?.image = image
        status.button?.contentTintColor = recording ? .systemRed : nil
        status.button?.title = recording ? " 录制中" : scrolling ? " 长截图" : ""
        status.button?.toolTip = "SnowAir 轻雪"
        menu.addItem(withTitle: "打开轻雪", action: #selector(openHome), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for tool in Tool.allCases {
            let name = tool == .record && recording ? "停止录制" : tool == .scroll && scrolling ? "完成长截图" : tool.info.title
            let item = menu.addItem(
                withTitle: name, action: #selector(choose(_:)),
                keyEquivalent: active.contains(tool) ? tool.info.key.lowercased() : "")
            item.keyEquivalentModifierMask = [.control, .option]
            item.target = self
            item.tag = tool.id
            item.image = NSImage(systemSymbolName: tool.info.icon, accessibilityDescription: name)
            if [.scroll, .board].contains(tool) { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "截图历史", action: #selector(openHistory), keyEquivalent: "").target = self
        menu.addItem(withTitle: "偏好设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "退出轻雪", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }

    @objc private func openHome() { show(.home) }
    @objc private func openSettings() { show(.settings) }
    @objc private func openHistory() { show(.history) }
    @objc private func choose(_ item: NSMenuItem) {
        if let tool = Tool(rawValue: item.tag) { run(tool) }
    }

    func show(_ target: Page) {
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
        windows.removeValue(forKey: ObjectIdentifier(window))
    }

    func run(_ tool: Tool) {
        switch tool {
        case .clipboard: show(.clipboard)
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

    func receive(_ image: CGImage, tool: Tool) {
        remember(image)
        switch tool {
        case .ocr: recognize(image)
        case .pin: pin(image)
        default:
            if autoCopy { copyImage(image) } else { edit(image) }
        }
    }

    func remember(_ image: CGImage) {
        if history.first?.image === image { return }
        history.insert(Shot(image: image), at: 0)
        var bytes = 0
        history = Array(
            history.prefix(20).prefix {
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

@MainActor func alert(_ title: String, _ message: String) {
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
