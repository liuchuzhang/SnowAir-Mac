import SwiftUI
import UniformTypeIdentifiers

struct ClipItem: Identifiable {
    var id = UUID()
    let clip: Clip
    var date = Date()
    var tag = ""
    var favorite = false
    var ocr = ""
}

extension Clip {
    var kind: String {
        switch self {
        case .mixed: return "图文"
        case .image: return "图片"
        case .files(let urls):
            if let url = urls.first {
                if url.hasDirectoryPath { return "文件夹" }
                if let type = UTType(filenameExtension: url.pathExtension) {
                    if type.conforms(to: .movie) { return "视频" }
                    if type.conforms(to: .audio) { return "音乐" }
                }
            }
            return "文件"
        case .text(let s):
            if s.range(of: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$", options: .regularExpression) != nil {
                return "色值"
            }
            if ["https", "http"].contains(URL(string: s)?.scheme) { return "链接" }
            return "文字"
        }
    }
    var provider: NSItemProvider {
        switch self {
        case .files(let urls):
            return urls.first.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider(object: title as NSString)
        case .text(let text): return NSItemProvider(object: text as NSString)
        case .mixed:
            let provider = NSItemProvider(object: title as NSString)
            if let html = try? Self.html(parts(for: .single)) {
                provider.registerDataRepresentation(forTypeIdentifier: UTType.html.identifier, visibility: .all) {
                    done in
                    done(Data(html.utf8), nil)
                    return nil
                }
            }
            return provider
        case .image(let image): return NSItemProvider(object: image.native)
        }
    }
    var thumbnail: CGImage? {
        switch self {
        case .mixed(_, let image, _), .image(let image): return image
        case .text(let text): return Images.note(text)
        case .files(let urls): return Images.note(urls.map(\.lastPathComponent).joined(separator: "\n"))
        }
    }
}

extension Images {
    static func note(_ value: String) -> CGImage? {
        let text = String(value.prefix(10000)) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 27), .foregroundColor: NSColor.black,
        ]
        let bounds = text.boundingRect(
            with: CGSize(width: 820, height: 1600), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs)
        let w = max(210, Int(bounds.width.rounded(.up)) + 64)
        let h = max(100, min(1664, Int(bounds.height.rounded(.up)) + 64))
        guard let ctx = canvas(width: w, height: h) else { return nil }
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.98, blue: 0.84, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(
            with: CGRect(x: 32, y: 32, width: w - 64, height: h - 64),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

@MainActor final class ClipStore: ObservableObject {
    @Published var items = [ClipItem]() { didSet { SnowAir.shared.archive.changed(.shared) } }
    private var last = 0
    private var timer: Timer?
    private var panel: NSPanel?
    private var previous: NSRunningApplication?
    @Published var enabled = prefs.bool(forKey: "clipHistory") {
        didSet {
            prefs.set(enabled, forKey: "clipHistory")
            startIfEnabled()
            if !enabled { SnowAir.shared.archive.flush(.shared) }
        }
    }
    func startIfEnabled() {
        timer?.invalidate()
        guard enabled else {
            items.removeAll()
            return
        }
        last = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        timer?.tolerance = 0.15
    }
    private func update() {
        let board = NSPasteboard.general
        guard enabled, board.changeCount != last else { return }
        last = board.changeCount
        guard !Preferences.matches("clipIgnore", app: NSWorkspace.shared.frontmostApplication),
            let clip = Clip.read(board), clip.size <= 64_000_000
        else { return }
        add(clip)
    }
    func add(_ clip: Clip) {
        var item = ClipItem(clip: clip)
        if case .text(let value) = clip,
            let i = items.firstIndex(where: {
                if case .text(let old) = $0.clip { return old == value }
                return false
            })
        {
            item = items.remove(at: i)
            item.date = Date()
        }
        items.insert(item, at: 0)
        let days = prefs.integer(forKey: "days")
        var total = 0
        let cap = max(1, prefs.integer(forKey: "clipLimit"))
        items = Array(
            items.filter { Record.retained($0.date, days: days) }.prefix(cap).prefix {
                total += $0.clip.size
                return total <= 96_000_000
            })
        if prefs.bool(forKey: "clipOCR") { recognize(item) }
    }
    func recognize(_ item: ClipItem) {
        guard let image = item.clip.picture else { return }
        Task {
            let text = await Task.detached(priority: .utility) { try? Recognition.read(image) }.value
            if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].ocr = text ?? "" }
        }
    }
    private var pendingPaste: Task<Void, Never>?
    func copy(_ clip: Clip, paste: Bool = false, mode: ClipOutput = .merged) {
        pendingPaste?.cancel()
        guard paste, let target = previous, !target.isTerminated else {
            clip.write(to: .general)
            last = NSPasteboard.general.changeCount
            return
        }
        guard AXIsProcessTrusted() else {
            clip.write(to: .general)
            last = NSPasteboard.general.changeCount
            showError("已复制", "自动粘贴需要在系统设置的「辅助功能」中允许轻雪。")
            return
        }
        let parts = clip.parts(for: mode)
        parts[0].write(to: .general)
        last = NSPasteboard.general.changeCount
        let initial = last
        target.activate(options: [])
        pendingPaste = Task { [weak self] in
            for (index, part) in parts.enumerated() {
                do { try await Task.sleep(for: .milliseconds(index == 0 ? 160 : 360)) } catch { return }
                guard let self, target.isActive, !Task.isCancelled, NSPasteboard.general.changeCount == initial else {
                    return
                }
                if index > 0 {
                    part.write(to: .general)
                    self.last = NSPasteboard.general.changeCount
                }
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)
                    event?.flags = .maskCommand
                    event?.postToPid(target.processIdentifier)
                }
            }
        }
    }
    func togglePanel() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            previous = front
        } else {
            previous = nil
        }
        if panel == nil {
            let p = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 580, height: 470),
                styleMask: [.nonactivatingPanel, .titled, .closable, .resizable], backing: .buffered, defer: false)
            p.title = "轻雪 · 剪贴板"
            p.contentView = NSHostingView(
                rootView: ClipList(store: self, floating: true).padding(18).frame(minWidth: 480, minHeight: 340))
            p.level = .floating
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.center()
            panel = p
        }
        panel?.makeKeyAndOrderFront(nil)
    }
    func pinWindow(_ value: Bool) { panel?.level = value ? .floating : .normal }
}

struct CardClick {
    private(set) var preview: UUID?
    private var last: UUID?
    private var time = Date.distantPast
    mutating func shouldOutput(_ id: UUID, double: Bool, now: Date = Date(), interval: TimeInterval) -> Bool {
        if !double || (last == id && now.timeIntervalSince(time) <= interval) {
            last = nil
            preview = nil
            return true
        }
        last = id
        time = now
        preview = preview == id ? nil : id
        return false
    }
}

struct ClipList: View {
    @ObservedObject var store: ClipStore
    var floating = false
    @State private var search = ""
    @State private var kind = "全部"
    @State private var tag = ""
    @State private var copied: UUID?
    @State private var clicks = CardClick()
    private var preview: UUID? { clicks.preview }
    @AppStorage("clipOutput") private var output = ClipOutput.single.rawValue
    var mode: ClipOutput { ClipOutput(rawValue: output) ?? .single }
    private func outputCard(_ item: ClipItem) {
        if multi {
            if !selection.insert(item.id).inserted { selection.remove(item.id) }
            return
        }
        guard clicks.shouldOutput(item.id, double: mode.doubleClick, interval: NSEvent.doubleClickInterval) else {
            copied = nil
            return
        }
        store.copy(item.clip, paste: floating && paste, mode: mode)
        copied = item.id
    }
    @State private var pinned = true
    @State private var selection = Set<UUID>()
    @State private var multi = false
    @AppStorage("pasteAfterCopy") private var paste = false
    var matches: [ClipItem] {
        store.items.filter { item in
            (kind == "全部" || kind == item.clip.kind || (kind == "收藏" && item.favorite))
                && (tag.isEmpty || item.tag == tag)
                && (search.isEmpty
                    || [item.tag, item.ocr, item.clip.title].contains { $0.localizedCaseInsensitiveContains(search) })
        }.sorted { $0.favorite && !$1.favorite }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Toggle("记录剪贴板", isOn: $store.enabled).toggleStyle(.switch)
                if floating { Toggle("置顶", isOn: $pinned).onChange(of: pinned) { store.pinWindow(pinned) } }
                Spacer()
                Text("\(matches.count) / \(store.items.count)").foregroundStyle(.secondary)
                if store.enabled {
                    Button(multi ? "结束多选" : "多选") {
                        multi.toggle()
                        selection.removeAll()
                    }
                    Button("清空") {
                        store.items = []
                        tag = ""
                        SnowAir.shared.archive.flush(.shared)
                    }
                }
            }
            Text(SnowAir.shared.archive.enabled ? "历史会加密保存在本机。关闭记录会清除剪贴板历史。" : "只在内存保留，退出或关闭即清空。普通文本可能包含敏感信息。").font(
                .caption
            ).foregroundStyle(.secondary)
            if store.enabled {
                HStack {
                    TextField("搜索剪贴板…", text: $search).textFieldStyle(.roundedBorder)
                    Picker("", selection: $kind) {
                        ForEach(["全部", "收藏", "文字", "图文", "图片", "链接", "色值", "文件", "文件夹", "视频", "音乐"], id: \.self) {
                            Text($0)
                        }
                    }.labelsHidden().frame(width: 90)
                    Picker("", selection: $tag) {
                        Text("全部标签").tag("")
                        ForEach(Set(store.items.map(\.tag).filter { !$0.isEmpty }).sorted(), id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 106)
                }
                HStack(spacing: 6) {
                    ForEach(["全部", "收藏", "文字", "图文", "图片", "文件", "视频"], id: \.self) { category in
                        Button(category) { kind = category }.buttonStyle(.plain).padding(.vertical, 4).padding(
                            .horizontal, 5
                        )
                        .background(kind == category ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 6))
                    }
                    Spacer()
                    Picker("输出", selection: $output) {
                        ForEach(ClipOutput.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }.labelsHidden().frame(width: 110).onChange(of: output) { clicks = CardClick() }
                }
                if multi {
                    HStack {
                        Text("已选 \(selection.count) 项")
                        Button("合并文字") {
                            let text = store.items.filter { selection.contains($0.id) }.map {
                                $0.ocr.isEmpty ? $0.clip.title : $0.ocr
                            }.joined(separator: "\n")
                            store.copy(.text(text), paste: floating && paste)
                        }.disabled(selection.isEmpty)
                        Button("批量上绳") {
                            for i in store.items where selection.contains(i.id) { SnowAir.shared.shelf.append(i.clip) }
                        }
                        Button("删除") {
                            store.items.removeAll { selection.contains($0.id) }
                            selection.removeAll()
                        }
                    }
                }
            }
            ScrollView {
                LazyVStack(spacing: 7) { ForEach(matches) { item in row(item) } }
            }.overlay { if matches.isEmpty { Text(store.enabled ? "暂无匹配记录" : "未启用记录").foregroundStyle(.secondary) } }
        }.tint(.pine)
            .onExitCommand { if floating { store.togglePanel() } }
    }
    func row(_ item: ClipItem) -> some View {
        HStack {
            if multi {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { selection.contains(item.id) },
                        set: { if $0 { selection.insert(item.id) } else { selection.remove(item.id) } })
                ).labelsHidden()
            }
            Button {
                outputCard(item)
            } label: {
                HStack {
                    if let image = item.clip.picture {
                        Image(decorative: image, scale: 1).resizable().scaledToFit().frame(
                            width: preview == item.id ? 168 : 62, height: preview == item.id ? 140 : 48)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(item.clip.title.prefix(preview == item.id ? 4000 : 350))).lineLimit(
                            preview == item.id ? 14 : 2)
                        if !item.ocr.isEmpty { Text(String(item.ocr.prefix(150))).lineLimit(1).font(.caption) }
                        Text("\(item.clip.kind)   \(item.tag)  \(item.date.formatted(date:.omitted,time:.shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(copied == item.id ? "已复制" : (mode.doubleClick ? "双击" : "") + (floating && paste ? "粘贴" : "复制"))
                        .foregroundStyle(Color.pine)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).onDrag { item.clip.provider }
            Button {
                if let i = lookup(item) { store.items[i].favorite.toggle() }
            } label: {
                Image(systemName: item.favorite ? "star.fill" : "star")
            }.buttonStyle(.plain)
            Menu {
                Button("编辑标签…") {
                    if let value = inputText("标签", initial: item.tag), let i = lookup(item) {
                        store.items[i].tag = value
                        tag = ""
                    }
                }
                Button("贴屏") { SnowAir.shared.pinClip(item.clip) }
                Button("加入晾衣架") { SnowAir.shared.shelf.append(item.clip) }
                switch item.clip {
                case .mixed(let text, let image, _):
                    Button("只复制文字") { store.copy(.text(text)) }
                    Button("只复制图片") { store.copy(.image(image)) }
                    Button("翻译文字") { SnowAir.shared.showText(text, translate: true) }
                    Button("识别图片") { store.recognize(item) }
                case .image(let image):
                    Button("识别并加入搜索") { store.recognize(item) }
                    Button("标注") { SnowAir.shared.edit(image) }
                    Button("另存为…") { exportPages([image], format: "png") }
                case .text(let text): Button("翻译") { SnowAir.shared.showText(text, translate: true) }
                case .files(let files): Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting(files) }
                }
                Button("删除", role: .destructive) { store.items.removeAll { $0.id == item.id } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).frame(width: 30)
        }.padding(10).background(Color.muted, in: .rect(cornerRadius: 9))
    }
    func lookup(_ item: ClipItem) -> Int? { store.items.firstIndex { $0.id == item.id } }
}

@MainActor final class Shelf: ObservableObject {
    @Published var items = [ClipItem]() { didSet { SnowAir.shared.archive.changed(.shared) } }
    private var panel: NSPanel?
    private var hover: Timer?
    private var autoShown = false
    func configureHover() {
        hover?.invalidate()
        guard prefs.bool(forKey: "shelfHover") else { return }
        hover = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.trackPointer() }
        }
    }
    private func trackPointer() {
        let p = NSEvent.mouseLocation
        if let panel, panel.isVisible {
            if autoShown && !panel.frame.insetBy(dx: -35, dy: -65).contains(p) && NSEvent.pressedMouseButtons == 0 {
                panel.orderOut(nil)
                autoShown = false
            }
        } else if let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }),
            p.y >= screen.frame.maxY - 3 && abs(p.x - screen.frame.midX) < 135 && !SnowAir.shared.capture.busy
        {
            show()
            autoShown = true
        }
    }
    func append(_ clip: Clip) {
        items.insert(ClipItem(clip: clip), at: 0)
        var total = 0
        items = Array(
            items.prefix(max(1, prefs.integer(forKey: "shelfCount"))).prefix {
                total += $0.clip.size
                return total <= 96_000_000
            })
    }
    func toggle() { if panel?.isVisible == true { panel?.orderOut(nil) } else { show() } }
    func show() {
        autoShown = false
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }
        let frame = screen.visibleFrame
        let w = min(frame.width - 24, 880)
        if panel == nil {
            let win = NSPanel(
                contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            win.contentView = NSHostingView(rootView: ShelfBar(store: self))
            win.backgroundColor = .clear
            win.isOpaque = false
            win.level = .floating
            win.isMovableByWindowBackground = true
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.hidesOnDeactivate = false
            win.isReleasedWhenClosed = false
            panel = win
        }
        panel?.setFrame(CGRect(x: frame.midX - w / 2, y: frame.maxY - 150, width: w, height: 144), display: true)
        panel?.orderFrontRegardless()
    }
}
struct ShelfBar: View {
    @ObservedObject var store: Shelf
    @State var copied: UUID?
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Label("轻雪晾衣架", systemImage: "tray.2").bold()
                Text("点按复制 · 拖出分享").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("便签") { if let note = inputText("新建便签"), !note.isEmpty { store.append(.text(note)) } }
                Button("剪贴板上绳") { if let clip = Clip.read(.general) { store.append(clip) } }
                Button("清空") { store.items = [] }
                Button {
                    store.toggle()
                } label: {
                    Image(systemName: "xmark")
                }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(store.items) { item in
                        Button {
                            item.clip.write(to: .general)
                            copied = item.id
                        } label: {
                            VStack {
                                if let image = item.clip.picture {
                                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(height: 51)
                                } else {
                                    Text(String(item.clip.title.prefix(180))).lineLimit(3).frame(height: 51)
                                }
                                Text(copied == item.id ? "已复制" : item.clip.kind).foregroundStyle(.secondary).font(
                                    .caption)
                            }.frame(width: 118, height: 80).background(Color.muted, in: .rect(cornerRadius: 9))
                        }.buttonStyle(.plain).onDrag { item.clip.provider }
                            .contextMenu {
                                Button("贴屏") { SnowAir.shared.pinClip(item.clip) }
                                Button("移除") { store.items.removeAll { $0.id == item.id } }
                            }
                    }
                }
            }.overlay { if store.items.isEmpty { Text("拖入文件、图片或文字").foregroundStyle(.secondary) } }
        }.padding(12).background(.regularMaterial, in: .rect(cornerRadius: 16))
            .onDrop(of: [UTType.fileURL, .image, .plainText], isTargeted: nil) { providers in
                for p in providers {
                    if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        p.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                            if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                                DispatchQueue.main.async { store.append(.files([url])) }
                            }
                        }
                    } else if p.canLoadObject(ofClass: NSImage.self) {
                        _ = p.loadObject(ofClass: NSImage.self) { object, _ in
                            DispatchQueue.main.async {
                                if let image = (object as? NSImage)?.cgImage(
                                    forProposedRect: nil, context: nil, hints: nil)
                                {
                                    store.append(.image(image))
                                }
                            }
                        }
                    } else {
                        _ = p.loadObject(ofClass: NSString.self) { object, _ in
                            if let text = object as? String { DispatchQueue.main.async { store.append(.text(text)) } }
                        }
                    }
                }
                return true
            }
    }
}
