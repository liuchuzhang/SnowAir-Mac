import CryptoKit
import Security
import SwiftUI

struct Record: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var group: String
    var tag = ""
    var favorite = false
    var text: String?
    var files: [URL]?
    var data: Data?
    var ocr: String?
    var imageFirst: Bool?
    mutating func set(_ clip: Clip) throws {
        switch clip {
        case .mixed(let value, let image, let first):
            text = value
            imageFirst = first
            data = try PictureType.png.encode(image)
        case .image(let image): data = try PictureType.png.encode(image)
        case .text(let value): text = value
        case .files(let urls): files = urls
        }
    }
    var clip: Clip? {
        if let text, data == nil { return .text(text) }
        if let files { return .files(files) }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        if let text { return .mixed(text, image, imageFirst: imageFirst ?? false) }
        return .image(image)
    }
    static func retained(_ date: Date, days: Int, now: Date = Date()) -> Bool {
        days == 0 || date >= now.addingTimeInterval(-Double(days) * 86400)
    }
}

enum Vault {
    static func key(create: Bool) throws -> SymmetricKey {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrAccount: "history-v1", kSecAttrService: "app.snowair.mac",
        ]
        var read = query
        read[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data { return SymmetricKey(data: bytes) }
        guard status == errSecItemNotFound && create else { throw Failure("无法从钥匙串读取历史密钥。原数据已保留。") }
        let key = SymmetricKey(size: .bits256)
        var save = query
        save[kSecValueData] = key.withUnsafeBytes { Data($0) }
        save[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(save as CFDictionary, nil) == errSecSuccess else { throw Failure("无法在钥匙串保存历史密钥。") }
        return key
    }
    static func seal(_ records: [Record], key: SymmetricKey) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let result = try AES.GCM.seal(encoder.encode(records), using: key).combined else { throw Failure("加密失败") }
        return result
    }
    static func open(_ data: Data, key: SymmetricKey) throws -> [Record] {
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        return try PropertyListDecoder().decode([Record].self, from: clear)
    }
}

// Only immutable snapshots cross over to the writer. PNG encoding and encryption can be expensive.
private struct ArchiveSnapshot {
    let media: [Record]
    let shots: [Shot]
    let clips: [ClipItem]
    let shelf: [ClipItem]
    let pins: [CGImage]
    let pinDate: Date
    let days: Int
    let file: URL
    let key: SymmetricKey

    func write() throws {
        var records = media
        for shot in shots {
            var r = Record(id: shot.id, date: shot.date, group: "shot", tag: shot.tag, favorite: shot.favorite)
            try r.set(.image(shot.image))
            records.append(r)
        }
        for (group, items) in [("clip", clips), ("shelf", shelf)] {
            for i in items {
                var r = Record(id: i.id, date: i.date, group: group, tag: i.tag, favorite: i.favorite, ocr: i.ocr)
                try r.set(i.clip)
                records.append(r)
            }
        }
        for pin in pins {
            var r = Record(date: pinDate, group: "pin")
            try r.set(.image(pin))
            records.append(r)
        }
        let data = try Vault.seal(records.filter { Record.retained($0.date, days: days) }, key: key)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
    }
}

@MainActor final class Archive: ObservableObject {
    private let writer = DispatchQueue(label: "app.snowair.mac.history", qos: .utility)
    private var revision = 0
    let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SnowAir/history-v1.enc")
    private var key: SymmetricKey?
    private var pending: Task<Void, Never>?
    private var ready = false
    @Published private(set) var enabled = false
    @Published var message = ""
    @Published var media: [Record] = [] { didSet { if ready { changed(.shared) } } }
    func restore(_ app: SnowAir) {
        guard prefs.bool(forKey: "storeHistory") else { return }
        do {
            let exists = FileManager.default.fileExists(atPath: file.path)
            let key = try Vault.key(create: !exists)
            let records = exists ? try Vault.open(Data(contentsOf: file), key: key) : []
            self.key = key
            let days = prefs.integer(forKey: "days")
            for r in records where Record.retained(r.date, days: days) {
                switch r.group {
                case "shot":
                    if case .image(let image) = r.clip {
                        app.history.append(Shot(id: r.id, image: image, date: r.date, tag: r.tag, favorite: r.favorite))
                    }
                case "clip", "shelf":
                    guard let clip = r.clip else { continue }
                    let item = ClipItem(
                        id: r.id, clip: clip, date: r.date, tag: r.tag, favorite: r.favorite, ocr: r.ocr ?? "")
                    if r.group == "shelf" {
                        app.shelf.items.append(item)
                    } else if app.clipboard.enabled {
                        app.clipboard.items.append(item)
                    }
                case "pin":
                    app.pinDate = r.date
                    if case .image(let image) = r.clip { app.lastPins.append(image) }
                case "video": media.append(r)
                default: break
                }
            }
            enabled = true
            ready = true
            changed(app)
        } catch { message = error.localizedDescription }
    }
    func setEnabled(_ value: Bool, app: SnowAir) {
        do {
            if value {
                guard !FileManager.default.fileExists(atPath: file.path) else { throw Failure("检测到现有历史，请重启后允许读取钥匙串。") }
                key = try Vault.key(create: true)
                enabled = true
                ready = true
                prefs.set(true, forKey: "storeHistory")
                flush(app)
            } else {
                pending?.cancel()
                revision += 1
                writer.sync {}
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                enabled = false
                ready = false
                key = nil
                prefs.set(false, forKey: "storeHistory")
                message = ""
            }
        } catch { message = error.localizedDescription }
    }
    func changed(_ app: SnowAir) {
        guard ready else { return }
        pending?.cancel()
        revision += 1
        let id = revision
        pending = Task {
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard id == revision, let snapshot = snapshot(app) else { return }
            writer.async { [weak self] in
                let issue = Result { try snapshot.write() }.failureMessage
                DispatchQueue.main.async { [weak self] in
                    if self?.revision == id { self?.message = issue }
                }
            }
        }
    }
    private func snapshot(_ app: SnowAir) -> ArchiveSnapshot? {
        guard ready, let key else { return nil }
        return ArchiveSnapshot(
            media: media, shots: app.history, clips: app.clipboard.items, shelf: app.shelf.items, pins: app.lastPins,
            pinDate: app.pinDate, days: prefs.integer(forKey: "days"), file: file, key: key)
    }
    func flush(_ app: SnowAir) {
        pending?.cancel()
        revision += 1
        guard let snapshot = snapshot(app) else { return }
        do {
            try writer.sync { try snapshot.write() }
            message = ""
        } catch { message = error.localizedDescription }
    }
}
extension Result where Failure == Error {
    fileprivate var failureMessage: String {
        if case .failure(let error) = self { return error.localizedDescription }
        return ""
    }
}

struct StorageOptions: View {
    let app: SnowAir
    @ObservedObject var storage = SnowAir.shared.archive
    @State var remove = false
    var body: some View {
        Toggle(
            "加密保存历史，退出后保留",
            isOn: Binding(
                get: { storage.enabled },
                set: { enabled in
                    if enabled { storage.setEnabled(true, app: app) } else { remove = true }
                })
        ).confirmationDialog("删除本机加密历史？已导出的文件将保留。", isPresented: $remove) {
            Button("删除并停止保存", role: .destructive) { storage.setEnabled(false, app: app) }
        }
        Text("保存截图、最近贴图、录像路径、晾衣架和已启用的剪贴板。密钥存入本机钥匙串。").foregroundStyle(.secondary).font(.caption)
        if !storage.message.isEmpty {
            Text(storage.message).foregroundStyle(.red)
            Button("清除存档…") { remove = true }
        }
    }
}

@MainActor func inputText(_ title: String, initial: String = "", above window: NSWindow? = nil) -> String? {
    let panel = NSAlert()
    panel.messageText = title
    let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 26))
    field.stringValue = initial
    panel.accessoryView = field
    if let window, window.level.rawValue >= NSWindow.Level.floating.rawValue {
        panel.window.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
    }
    panel.window.initialFirstResponder = field
    panel.addButton(withTitle: "确定")
    panel.addButton(withTitle: "取消")
    NSApp.activate()
    return panel.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

struct LibraryView: View {
    @ObservedObject var app: SnowAir
    @ObservedObject var archive = SnowAir.shared.archive
    @State var tab = 0
    @State var query = ""
    @State var days = 0
    @State var starred = false
    @State var clearing = false
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("记录", selection: $tab) {
                    Text("截图").tag(0)
                    Text("录屏").tag(1)
                    Text("贴图").tag(2)
                    Text("保存目录").tag(3)
                }.labelsHidden().pickerStyle(.segmented)
                Spacer()
                Button("打开目录") { app.run(.folder) }
                if tab != 3 { Button("清空此类…", role: .destructive) { clearing = true } }
            }.confirmationDialog("清除此类全部记录？已保存文件不受影响。", isPresented: $clearing) {
                Button("清空记录", role: .destructive) {
                    switch tab {
                    case 0: app.history.removeAll()
                    case 1: archive.media.removeAll()
                    default: app.lastPins.removeAll()
                    }
                    archive.flush(app)
                }
            }
            if tab != 2 {
                HStack {
                    TextField("搜索文件名或标签", text: $query).textFieldStyle(.roundedBorder)
                    Picker("", selection: $days) {
                        Text("不限时间").tag(0)
                        Text("近 24 小时").tag(1)
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                    }.frame(width: 125)
                    if tab != 3 { Toggle("收藏", isOn: $starred) }
                }
            }
            if tab == 0 || tab == 2 {
                let shots =
                    tab == 2
                    ? app.lastPins.map { Shot(image: $0) }
                    : app.history.filter {
                        (!starred || $0.favorite) && Record.retained($0.date, days: days)
                            && (query.isEmpty || $0.tag.localizedCaseInsensitiveContains(query))
                    }
                if shots.isEmpty { ContentUnavailableView("暂无匹配图片", systemImage: "photo") }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 14) {
                        ForEach(shots) { shot in
                            VStack {
                                Button {
                                    app.edit(shot.image)
                                } label: {
                                    Image(decorative: shot.image, scale: 1).resizable().scaledToFit().frame(
                                        maxWidth: .infinity
                                    ).frame(height: 106).background(Color.muted)
                                }.buttonStyle(.plain)
                                if tab == 0 {
                                    Text(
                                        shot.tag.isEmpty
                                            ? shot.date.formatted(date: .abbreviated, time: .shortened) : shot.tag
                                    ).lineLimit(1).font(.caption)
                                }
                                HStack {
                                    Button {
                                        copyImage(shot.image)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                    }.help("复制")
                                    Button {
                                        app.pin(shot.image)
                                    } label: {
                                        Image(systemName: "pin")
                                    }.help("贴图")
                                    Button {
                                        app.recognize(shot.image)
                                    } label: {
                                        Image(systemName: "text.viewfinder")
                                    }.help("识别")
                                    Button {
                                        save(shot.image)
                                    } label: {
                                        Image(systemName: "square.and.arrow.down")
                                    }.help("保存")
                                    if tab == 0 { shotMenu(shot) }
                                }.buttonStyle(.borderless).padding(.bottom, 8)
                            }.background(.background, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
                        }
                    }
                }
            } else {
                media
            }
        }
    }
    func shotMenu(_ shot: Shot) -> some View {
        Menu {
            Button(shot.favorite ? "取消收藏" : "收藏") {
                if let idx = app.history.firstIndex(where: { $0.id == shot.id }) { app.history[idx].favorite.toggle() }
            }
            Button("编辑标签…") {
                if let value = inputText("图片标签", initial: shot.tag),
                    let idx = app.history.firstIndex(where: { $0.id == shot.id })
                {
                    app.history[idx].tag = value
                }
            }
            Button("加入晾衣架") { app.shelf.append(.image(shot.image)) }
            Button("删除", role: .destructive) { app.history.removeAll { $0.id == shot.id } }
        } label: {
            Image(systemName: shot.favorite ? "star.fill" : "ellipsis.circle")
        }.menuStyle(.borderlessButton).frame(width: 28)
    }
    var media: some View {
        let entries = (tab == 1 ? archive.media : localFiles()).filter { r in
            let name = (r.files?.first?.lastPathComponent ?? "") + " " + r.tag
            return (query.isEmpty || name.localizedCaseInsensitiveContains(query))
                && Record.retained(r.date, days: days) && (tab == 3 || !starred || r.favorite)
        }
        return List(entries) { entry in
            if let url = entry.files?.first {
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text(entry.tag + " " + entry.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开") { NSWorkspace.shared.open(url) }
                    Button("定位") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    if tab == 1 {
                        Menu("更多") {
                            Button(entry.favorite ? "取消收藏" : "收藏") {
                                if let i = archive.media.firstIndex(where: { $0.id == entry.id }) {
                                    archive.media[i].favorite.toggle()
                                }
                            }
                            Button("标签…") {
                                if let tag = inputText("录像标签", initial: entry.tag),
                                    let i = archive.media.firstIndex(where: { $0.id == entry.id })
                                {
                                    archive.media[i].tag = tag
                                }
                            }
                            Button("删除记录") { archive.media.removeAll { $0.id == entry.id } }
                        }.frame(width: 66)
                    }
                }
            }
        }.overlay { if entries.isEmpty { ContentUnavailableView("暂无匹配文件", systemImage: "folder") } }
    }
    func localFiles() -> [Record] {
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: app.folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles))
            ?? []
        return urls.filter {
            ["png", "jpg", "jpeg", "heic", "tiff", "mov", "mp4", "gif", "webp", "pdf", "pptx"].contains(
                $0.pathExtension.lowercased())
        }.map {
            Record(
                date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast, group: "file", files: [$0])
        }.sorted { $0.date > $1.date }
    }
}
