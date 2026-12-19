import CoreImage
import SwiftUI
import Translation
import Vision

enum Recognition {
    static func code(_ text: String) throws -> CGImage {
        guard !text.isEmpty, text.utf8.count <= 2300,
            let raw = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8)])?.outputImage
        else { throw Failure("文本过长或为空，请缩短后重试。") }
        let padded = raw.extent.insetBy(dx: -4, dy: -4)
        let background = CIImage(color: .white).cropped(to: padded)
        let output = raw.composited(over: background).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let result = CIContext().createCGImage(output, from: output.extent) else { throw Failure("无法生成二维码。") }
        return result
    }

    static func straighten(_ image: CGImage, degrees: Double) throws -> CGImage {
        guard degrees != 0 else { return image }
        let angle = CGFloat(degrees) * .pi / 180
        let size = CGRect(origin: .zero, size: image.size).applying(CGAffineTransform(rotationAngle: angle)).size
        guard let context = Images.canvas(width: Int(ceil(size.width)), height: Int(ceil(size.height))) else {
            throw Failure("旋转后图片过大。")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.translateBy(x: CGFloat(context.width) / 2, y: CGFloat(context.height) / 2)
        context.rotate(by: -angle)
        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(
                x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height)
        )
        guard let output = context.makeImage() else { throw Failure("校正失败。") }
        return output
    }

    // Reflow upright CJK glyphs one cell at a time without rotating the glyphs themselves.
    static func horizontalText(_ image: CGImage, columns: Int, rows: Int, rtl: Bool) throws -> CGImage {
        guard (1...40).contains(columns), (1...150).contains(rows), image.width >= columns, image.height >= rows else {
            throw Failure("请检查列数与每列字数。")
        }
        let w = image.width / columns
        let h = image.height / rows
        guard let context = Images.canvas(width: w * rows, height: h * columns) else { throw Failure("文字区域过大，请分批识别。") }
        for line in 0..<columns {
            let column = rtl ? columns - 1 - line : line
            for i in 0..<rows {
                let x = column * image.width / columns
                let y = i * image.height / rows
                let box = CGRect(
                    x: x, y: y, width: (column + 1) * image.width / columns - x,
                    height: (i + 1) * image.height / rows - y)
                guard let part = image.cropping(to: box) else { throw Failure("无法拆分字格。") }
                context.draw(part, in: CGRect(x: i * w, y: (columns - line - 1) * h, width: w, height: h))
            }
        }
        guard let result = context.makeImage() else { throw Failure("竖排重排失败。") }
        return result
    }

    struct Line {
        let text: String
        let box: CGRect
    }
    static func scan(_ image: CGImage) throws -> [Line] {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        let language = Preferences.value("ocrLang")
        if language == "auto" || language.isEmpty {
            text.automaticallyDetectsLanguage = true
        } else {
            let supported = try text.supportedRecognitionLanguages()
            text.recognitionLanguages = [language, "en-US", "zh-Hant"].filter { supported.contains($0) }
        }
        text.usesLanguageCorrection = true
        let codes = VNDetectBarcodesRequest()
        codes.symbologies = [.qr, .aztec, .dataMatrix, .ean13, .code128, .pdf417]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, codes])
        var lines =
            text.results?.compactMap { result in
                result.topCandidates(1).first.map { Line(text: $0.string, box: result.boundingBox) }
            } ?? []
        lines +=
            codes.results?.compactMap { result in
                result.payloadStringValue.map { Line(text: $0, box: result.boundingBox) }
            } ?? []
        return lines
    }
    static func read(_ image: CGImage) throws -> String {
        try scan(image).map(\.text).joined(separator: "\n")
    }
    static func overlay(_ image: CGImage, lines: [Line], text: String) -> CGImage? {
        let strings = text.components(separatedBy: "\n")
        guard lines.count == strings.count, let ctx = Images.canvas(width: image.width, height: image.height) else {
            return nil
        }
        ctx.draw(image, in: CGRect(origin: .zero, size: image.size))
        ctx.translateBy(x: 0, y: image.size.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for (s, line) in zip(strings, lines) {
            let b = line.box
            let rect = CGRect(
                x: b.minX * image.size.width, y: (1 - b.maxY) * image.size.height, width: b.width * image.size.width,
                height: b.height * image.size.height)
            NSColor.white.setFill()
            rect.insetBy(dx: -2, dy: -2).fill()
            let string = s as NSString
            let measure = string.size(withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
            let scale = min(rect.width / max(1, measure.width), rect.height / max(1, measure.height))
            string.draw(
                at: rect.origin,
                withAttributes: [.font: NSFont.systemFont(ofSize: max(1, 20 * scale)), .foregroundColor: NSColor.black])
        }
        return ctx.makeImage()
    }
}

extension SnowAir {
    func recognize(_ image: CGImage) { showText("", image: image) }
    func showText(_ text: String, translate: Bool = false, image: CGImage? = nil) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: translate ? 715 : 680, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.title = translate ? "轻雪 · 快捷翻译" : "轻雪 · 文字与条码识别"
        window.level = translate ? .floating : .normal
        window.contentView = NSHostingView(
            rootView: TextPanel(
                text: text, image: image, translate: translate,
                setPin: { [weak window] enabled in
                    window?.level = enabled ? .floating : .normal
                }))
        window.center()
        present(window)
    }
}

struct TranslationEntry: Identifiable {
    let id = UUID()
    var original: String
    var result: String
}

struct TextPanel: View {
    @State var text: String
    let image: CGImage?
    let translate: Bool
    var setPin: (Bool) -> Void = { _ in }
    @State private var pinned = true
    @State private var historyVisible = true
    @ObservedObject private var app = SnowAir.shared
    @State private var loading = false
    @State private var message = ""
    @State private var result = ""
    @State private var showing = false
    @State private var lines = [Recognition.Line]()
    @State private var source = "auto"
    @AppStorage("targetLanguage") private var target = "zh-Hans"
    @State private var config: TranslationSession.Configuration?
    @State private var prepare = false
    @State private var replaced: CGImage?
    @State private var compare = false
    @State private var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "de", "es", "fr", "it", "ru"]
    @State private var copied = false
    @State private var correcting = false
    var value: String { result.isEmpty ? text : result }
    private var quick: Bool { translate && image == nil }
    func resetText() {
        text = ""
        result = ""
        message = ""
        replaced = nil
    }
    var historyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("翻译历史").fontWeight(.semibold)
                Spacer()
                Button("清空") { app.translations.removeAll() }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Button {
                resetText()
            } label: {
                Label("新建翻译", systemImage: "plus").frame(maxWidth: .infinity).padding(10)
                    .background(Color.muted, in: .rect(cornerRadius: 10))
            }.buttonStyle(.plain).disabled(loading)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(app.translations) { entry in
                        Button {
                            text = entry.original
                            result = entry.result
                            message = ""
                            replaced = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.original).lineLimit(2)
                                Text(entry.result).lineLimit(2).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(loading)
                        Divider()
                    }
                }
            }
        }.padding(14).frame(width: 192).background(Color.muted)
    }
    var body: some View {
        HStack(spacing: 0) {
            workspace
            if historyVisible && translate {
                Divider()
                historyPanel
            }
        }.background(Color(nsColor: .windowBackgroundColor))
    }
    var workspace: some View {
        VStack(spacing: 12) {
            HStack {
                if translate {
                    Button {
                        historyVisible.toggle()
                    } label: {
                        EditorIcon("翻译历史", symbol: "sidebar.right", side: 28, selected: historyVisible)
                    }.buttonStyle(.plain)
                    Button {
                        pinned.toggle()
                        setPin(pinned)
                    } label: {
                        EditorIcon("窗口置顶", .pin, side: 28, selected: pinned)
                    }.buttonStyle(.plain)
                }
                Button("新建") { resetText() }.disabled(loading)
                Spacer()
                Button("查词典") {
                    var parts = URLComponents()
                    parts.scheme = "dict"
                    parts.host = ""
                    parts.path = "/" + String(text.prefix(256))
                    if let url = parts.url { NSWorkspace.shared.open(url) }
                }.disabled(text.isEmpty)
                Menu("更多") {
                    Button("下载系统语言包…") { request(download: true) }
                    Button("系统翻译浮窗") { showing = true }
                    Button("去除换行") { text = text.replacingOccurrences(of: "\n", with: " ") }
                    Button("保存文本…") { saveText() }
                    Button("生成二维码") {
                        do { app.pin(try Recognition.code(value)) } catch { message = error.localizedDescription }
                    }.disabled(value.isEmpty)
                    Button("复制为图片") { if let picture = Images.note(value) { copyImage(picture) } }
                    Button("加入晾衣架") { app.shelf.append(.text(value)) }
                }.frame(width: 78)
                    .translationPresentation(isPresented: $showing, text: text) { result = $0 }
            }
            if let image {
                HStack {
                    Image(decorative: compare ? image : replaced ?? image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 155).background(Color.muted, in: .rect(cornerRadius: 9))
                    VStack {
                        Button("校正与竖排…") { correcting = true }
                            .popover(isPresented: $correcting) { OCRCorrection(image: image, translate: translate) }
                        if let replaced {
                            Button(compare ? "显示译图" : "对比原图") { compare.toggle() }
                            Button("复制译图") { copyImage(replaced) }
                            Button("贴译图") { app.pin(replaced) }
                        } else {
                            Button("贴原图") { app.pin(image) }
                        }
                    }
                }
            }
            HStack {
                languageMenu($source, auto: true)
                Button {
                    if source != "auto" {
                        let old = target
                        target = source
                        source = old
                        let prev = text
                        text = result
                        result = prev
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }.disabled(source == "auto")
                languageMenu($target, auto: false)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("翻译") { request(download: false) }.keyboardShortcut(.return, modifiers: .command).disabled(
                    loading || text.isEmpty
                ).buttonStyle(.borderedProminent)
            }
            if quick {
                editor($result, placeholder: "输入文本开始翻译")
                editor($text, placeholder: "输入或粘贴原文，⌘↩ 翻译").frame(height: 135)
            } else {
                HStack {
                    editor($text, placeholder: "输入或粘贴原文")
                    editor($result, placeholder: "译文")
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).lineLimit(3) }
            HStack {
                Text("\(text.count) 字符").foregroundStyle(.secondary)
                Spacer()
                Button("贴屏") { app.pinClip(.text(value)) }.disabled(value.isEmpty)
                Button("复制原文") { Clip.text(text).write(to: .general) }.disabled(text.isEmpty)
                Button(copied ? "已复制" : "复制译文") {
                    Clip.text(result).write(to: .general)
                    copied = true
                }.disabled(result.isEmpty)
            }
        }.padding(18).frame(minWidth: 475, minHeight: image == nil ? 430 : 515).tint(.pine)
            .onChange(of: result) { copied = false }
            .translationTask(config) { session in
                let input = text
                do {
                    if prepare {
                        try await session.prepareTranslation()
                        message = "语言包已就绪"
                    } else {
                        let output: String
                        if image != nil && input.components(separatedBy: "\n").count == lines.count {
                            let requests = input.components(separatedBy: "\n").map {
                                TranslationSession.Request(sourceText: $0)
                            }
                            output = try await session.translations(from: requests).map(\.targetText).joined(
                                separator: "\n")
                            if let image { replaced = Recognition.overlay(image, lines: lines, text: output) }
                        } else {
                            output = try await session.translate(input).targetText
                        }
                        result = output
                        app.translations.insert(TranslationEntry(original: input, result: output), at: 0)
                        app.translations = Array(app.translations.prefix(40))
                    }
                } catch { if !Task.isCancelled { message = "翻译失败 · " + error.localizedDescription } }
                loading = false
            }
            .task {
                if let image {
                    loading = true
                    do {
                        let found = try await Task.detached(priority: .userInitiated) { try Recognition.scan(image) }
                            .value
                        lines = found
                        text = found.map(\.text).joined(separator: "\n")
                        if text.isEmpty { message = "未发现可识别的文字或条码。" }
                    } catch { message = error.localizedDescription }
                    loading = false
                }
                if translate && !text.isEmpty {
                    if text.range(of: "[一-龥]", options: .regularExpression) != nil && target.hasPrefix("zh") {
                        target = "en"
                    }
                    request(download: false)
                }
                let ids = await LanguageAvailability().supportedLanguages.map { $0.minimalIdentifier }
                languages = Set(ids + languages).sorted()
            }
    }
    func request(download: Bool) {
        guard !download || source != "auto" else {
            message = "请先指定源语言。"
            return
        }
        guard source != target else {
            message = "请选择不同的目标语言。"
            return
        }
        message = ""
        prepare = download
        loading = true
        replaced = nil
        compare = false
        let selection = TranslationSession.Configuration(
            source: source == "auto" ? nil : Locale.Language(identifier: source),
            target: Locale.Language(identifier: target))
        if config == selection { config?.invalidate() } else { config = selection }
    }
    func languageMenu(_ language: Binding<String>, auto: Bool) -> some View {
        LanguageChooser(language: language, languages: languages, auto: auto) {
            if !auto && !text.isEmpty && !loading && (translate || !result.isEmpty) { request(download: false) }
        }.disabled(loading)
    }
    func editor(_ binding: Binding<String>, placeholder: String) -> some View {
        TextEditor(text: binding).font(.system(size: 15)).padding(9)
            .scrollContentBackground(.hidden).background(.background, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
            .overlay(alignment: .topLeading) {
                if binding.wrappedValue.isEmpty {
                    Text(placeholder).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                }
            }
    }
    func saveText() {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "SnowAir.txt"
        if dialog.runModal() == .OK, let url = dialog.url {
            do { try value.write(to: url, atomically: true, encoding: .utf8) } catch {
                showError("保存失败", error.localizedDescription)
            }
        }
    }
}

enum ClipOutput: String, CaseIterable {
    case single = "单击连续"
    case merged = "单击合并"
    case double = "双击连续"
    case doubleMerged = "双击合并"
    var doubleClick: Bool { self == .double || self == .doubleMerged }
    var merge: Bool { self == .merged || self == .doubleMerged }
}

enum Clip {
    case text(String)
    case image(CGImage)
    case files([URL])
    case mixed(String, CGImage, imageFirst: Bool)

    var picture: CGImage? {
        switch self {
        case .image(let image), .mixed(_, let image, _): return image
        default: return nil
        }
    }
    func parts(for mode: ClipOutput) -> [Clip] {
        if case .mixed(let text, let image, let first) = self, !mode.merge {
            return first ? [.image(image), .text(text)] : [.text(text), .image(image)]
        }
        return [self]
    }
    static func html(_ components: [Clip]) throws -> String {
        let rows = try components.map { item -> String in
            if case .image(let image) = item {
                let data = try PictureType.png.encode(image)
                return "<img src=\"data:image/png;base64,\(data.base64EncodedString())\">"
            }
            let escaped = item.title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
                of: "<", with: "&lt;"
            ).replacingOccurrences(of: ">", with: "&gt;")
            return "<div style=\"white-space:pre-wrap\">" + escaped + "</div>"
        }
        return "<meta charset=\"utf-8\">" + rows.joined()
    }
    var title: String {
        switch self {
        case .text(let text), .mixed(let text, _, _): return text
        case .image(let image): return "图片 · \(image.width) × \(image.height)"
        case .files(let urls): return urls.map(\.lastPathComponent).joined(separator: "、")
        }
    }
    var size: Int {
        switch self {
        case .mixed(let text, let image, _): return text.utf8.count + image.bytesPerRow * image.height
        case .image(let image): return image.bytesPerRow * image.height
        default: return title.utf8.count
        }
    }
    @MainActor func write(to board: NSPasteboard) {
        board.clearContents()
        switch self {
        case .text(let text): board.setString(text, forType: .string)
        case .mixed(let text, let image, let first):
            if let html = try? Clip.html(parts(for: .single)) { board.setString(html, forType: .html) }
            if first, let png = try? PictureType.png.encode(image) { board.setData(png, forType: .png) }
            board.setString(text, forType: .string)
            if !first, let png = try? PictureType.png.encode(image) { board.setData(png, forType: .png) }
        case .image(let image): board.writeObjects([image.native])
        case .files(let urls): board.writeObjects(urls as [NSURL])
        }
    }
    @MainActor static func read(_ board: NSPasteboard) -> Clip? {
        let excluded = [
            "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
        ]
        guard let types = board.types, !types.contains(where: { excluded.contains($0.rawValue) }) else { return nil }
        if types.contains(.fileURL),
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return .files(urls)
        }
        let text = board.string(forType: .string).flatMap { !$0.isEmpty && $0.utf8.count <= 1_000_000 ? $0 : nil }
        if let i = types.firstIndex(where: { $0 == .png || $0 == .tiff }),
            let image = NSImage(pasteboard: board)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        {
            if let text {
                let order = board.pasteboardItems ?? []
                let firstImage = order.firstIndex { $0.types.contains(.png) || $0.types.contains(.tiff) }
                let firstText = order.firstIndex { $0.types.contains(.string) }
                let imageFirst =
                    firstImage == firstText
                    ? i < (types.firstIndex(of: .string) ?? types.endIndex) : (firstImage ?? .max) < (firstText ?? .max)
                return .mixed(text, image, imageFirst: imageFirst)
            }
            return .image(image)
        }
        if let text { return .text(text) }
        return nil
    }
}

private struct OCRCorrection: View {
    let image: CGImage
    let translate: Bool
    @Environment(\.dismiss) var dismiss
    @State private var angle = 0.0
    @State private var vertical = false
    @State private var columns = 1
    @State private var rows = 8
    @State private var rtl = true
    @State private var errorMessage = ""
    var body: some View {
        VStack(spacing: 12) {
            Picker("版式", selection: $vertical) {
                Text("纠偏与旋转").tag(false)
                Text("竖排中文").tag(true)
            }.pickerStyle(.segmented)
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(width: 220, height: 150).rotationEffect(.degrees(vertical ? 0 : angle))
                .frame(width: 300, height: 270)
            if vertical {
                Text("请紧贴等距文字框选。每列按自上而下的顺序重排。").font(.caption)
                Stepper("列数  \(columns)", value: $columns, in: 1...40)
                Stepper("每列字数  \(rows)", value: $rows, in: 1...150)
                Toggle("从右向左读列", isOn: $rtl)
            } else {
                Slider(value: $angle, in: -180...180, step: 0.5)
                HStack {
                    Button("向左 90°") { angle = -90 }
                    Button("重置") { angle = 0 }
                    Button("向右 90°") { angle = 90 }
                    Text("\(angle,specifier:"%.1f")°").monospacedDigit()
                }
            }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
            Button("重新识别") {
                do {
                    let adjusted =
                        try vertical
                        ? Recognition.horizontalText(image, columns: columns, rows: rows, rtl: rtl)
                        : Recognition.straighten(image, degrees: angle)
                    dismiss()
                    SnowAir.shared.showText("", translate: translate, image: adjusted)
                } catch { errorMessage = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
        }.padding(16).frame(width: 350)
    }
}

private struct LanguageChooser: View {
    @Binding var language: String
    let languages: [String]
    let auto: Bool
    let changed: () -> Void
    @State private var show = false
    @State private var search = ""
    func title(_ id: String) -> String {
        id == "auto" ? "自动检测" : Locale(identifier: "zh-Hans").localizedString(forIdentifier: id) ?? id
    }
    var choices: [String] {
        ((auto ? ["auto"] : []) + languages).filter {
            search.isEmpty || title($0).localizedCaseInsensitiveContains(search)
                || $0.localizedCaseInsensitiveContains(search)
        }
    }
    var body: some View {
        Button {
            search = ""
            show = true
        } label: {
            HStack {
                Text(title(language)).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }.padding(8).frame(width: 132).background(Color.muted, in: .rect(cornerRadius: 7))
        }.buttonStyle(.plain).popover(isPresented: $show) {
            VStack {
                TextField("搜索语言或代码", text: $search).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(choices, id: \.self) { id in
                            Button {
                                show = false
                                guard language != id else { return }
                                language = id
                                changed()
                            } label: {
                                HStack {
                                    Text(title(id))
                                    Spacer()
                                    if language == id { Image(systemName: "checkmark").foregroundStyle(Color.pine) }
                                }.padding(7).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(10).frame(width: 242, height: 295)
        }
    }
}
