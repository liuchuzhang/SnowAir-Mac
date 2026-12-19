import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum PictureType: String, CaseIterable, Codable {
    case png, jpeg, heic, tiff
    var type: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }
    func encode(_ image: CGImage, quality: Double = 0.9) throws -> Data {
        let result = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(result, type.identifier as CFString, 1, nil) else {
            throw Failure("不支持该编码。")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure("图片编码失败。") }
        return result as Data
    }
}

enum Documents {
    static func insetPages(_ images: [CGImage], margin: Int, color: NSColor) throws -> [CGImage] {
        guard margin > 0 else { return images }
        var remaining = 64_000_000
        return try images.map { image in
            let width = image.width + margin * 2
            let height = image.height + margin * 2
            remaining -= width * height
            guard remaining >= 0, let ctx = Images.canvas(width: width, height: height) else {
                throw Failure("添加边框后的页面过大。")
            }
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: margin, y: margin, width: image.width, height: image.height))
            guard let page = ctx.makeImage() else { throw Failure("页面合成失败。") }
            return page
        }
    }
    static func pdf(_ pages: [CGImage], to url: URL) throws {
        guard !pages.isEmpty, let pdf = CGContext(url as CFURL, mediaBox: nil, nil) else { throw Failure("无法写入 PDF。") }
        for image in pages {
            var box = CGRect(origin: .zero, size: image.size)
            let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            pdf.beginPDFPage([kCGPDFContextMediaBox: data] as CFDictionary)
            pdf.draw(image, in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
    static func slides(_ pages: [CGImage], to url: URL, quality: Double) throws {
        guard let deck = snowDeckCreate() else { throw Failure("无法创建演示文稿。") }
        defer { snowDeckDestroy(deck) }
        for page in pages {
            let data = try PictureType.jpeg.encode(page, quality: quality)
            data.withUnsafeBytes { buffer in
                snowDeckAdd(
                    deck, buffer.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(page.width),
                    Int32(page.height))
            }
        }
        guard snowDeckSave(deck, url.path) else { throw Failure("无法写入 PPTX。") }
    }
    static func load(_ urls: [URL], limit: Int = 64_000_000) throws -> [CGImage] {
        var remaining = limit
        var pages = [CGImage]()
        func append(_ image: CGImage?) throws {
            guard let image else { throw Failure("无法读取图片或文档页面。") }
            remaining -= image.width * image.height
            guard remaining >= 0 else { throw Failure("超过可用像素预算，请分批导入。") }
            pages.append(image)
        }
        for url in urls {
            if url.pathExtension.lowercased() == "pdf" {
                guard let pdf = PDFDocument(url: url), !pdf.isLocked else { throw Failure("文档无法读取或需要密码。") }
                for i in 0..<pdf.pageCount {
                    guard let page = pdf.page(at: i) else { continue }
                    let box = page.bounds(for: .cropBox)
                    let factor = min(2, 2048 / max(1, box.width, box.height))
                    let size = NSSize(width: box.width * factor, height: box.height * factor)
                    try append(
                        page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil))
                }
            } else {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    throw Failure("无法读取 \(url.lastPathComponent)")
                }
                try append(
                    CGImageSourceCreateThumbnailAtIndex(
                        src, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: min(16384, Int(sqrt(Double(max(remaining, 0)))) * 2),
                        ] as CFDictionary))
            }
        }
        return pages
    }

    @MainActor static func choose() throws -> [CGImage] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            .image, .pdf, UTType(filenameExtension: "pptx") ?? .presentation,
            UTType(filenameExtension: "ppt") ?? .presentation,
        ]
        panel.allowsMultipleSelection = true
        panel.message = "选择图片、PDF 或演示文稿。PPT / PPTX 将通过本机 Keynote 打开并转换。"
        guard panel.runModal() == .OK else { return [] }
        var files = panel.urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        for index in files.indices where ["ppt", "pptx"].contains(files[index].pathExtension.lowercased()) {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let pdf = temp.appendingPathComponent("\(index).pdf")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = [
                "-e",
                """
                on run args
                    set inputFile to POSIX file (item 1 of args)
                    set outputFile to POSIX file (item 2 of args)
                    tell application "Keynote"
                        set deck to open inputFile
                        export deck to outputFile as PDF
                    end tell
                end run
                """, files[index].path, pdf.path,
            ]
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw Failure("需要安装 Keynote 并允许自动化访问。也可以先导出为 PDF 再导入。") }
            files[index] = pdf
        }
        return try load(files)
    }
}

enum Transform: String, CaseIterable {
    case left = "逆时针旋转"
    case right = "顺时针旋转"
    case horizontal = "水平翻转"
    case vertical = "垂直翻转"
    func apply(_ image: CGImage) -> CGImage {
        let rotate = self == .left || self == .right
        let size = rotate ? CGSize(width: image.height, height: image.width) : image.size
        guard let ctx = Images.canvas(width: Int(size.width), height: Int(size.height)) else { return image }
        ctx.translateBy(x: size.width / 2, y: size.height / 2)
        switch self {
        case .left: ctx.rotate(by: .pi / 2)
        case .right: ctx.rotate(by: -.pi / 2)
        case .horizontal: ctx.scaleBy(x: -1, y: 1)
        case .vertical: ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(
            image,
            in: CGRect(
                x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height)
        )
        return ctx.makeImage() ?? image
    }
}

struct Montage {
    enum Layout: String, CaseIterable {
        case grid = "网格"
        case vertical = "纵向"
        case horizontal = "横向"
        case free = "自由"
    }
    var layout = Layout.grid
    var width = 1600
    var height = 1200
    var columns = 2
    var margin: CGFloat = 24
    var gap: CGFloat = 16
    var corner: CGFloat = 12
    var fill = false
    var background = Color.white
    var frames: [CGRect] = []

    func tiles(_ count: Int) -> [CGRect] {
        if layout == .free && frames.count == count { return frames }
        guard count > 0 else { return [] }
        let cols = layout == .horizontal ? count : layout == .vertical ? 1 : min(count, max(1, columns))
        let rows = (count + cols - 1) / cols
        let w = CGFloat(width)
        let h = CGFloat(height)
        let dx = min(gap, w / CGFloat(cols) * 0.5)
        let dy = min(gap, h / CGFloat(rows) * 0.5)
        let m = min(margin, min(w, h) * 0.2)
        let stepX = (w - 2 * m + dx) / CGFloat(cols)
        let stepY = (h - 2 * m + dy) / CGFloat(rows)
        return (0..<count).map { i in
            CGRect(
                x: (CGFloat(i % cols) * stepX + m) / w, y: (CGFloat(i / cols) * stepY + m) / h, width: (stepX - dx) / w,
                height: (stepY - dy) / h)
        }
    }

    static func fit(_ size: CGSize, in box: CGRect, fill: Bool) -> CGRect {
        let x = box.width / size.width
        let y = box.height / size.height
        let factor = fill ? max(x, y) : min(x, y)
        let w = size.width * factor
        let h = size.height * factor
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    func render(_ images: [CGImage]) throws -> CGImage {
        guard !images.isEmpty, let ctx = Images.canvas(width: width, height: height) else {
            throw Failure("请检查图片和画布尺寸，最大 6400 万像素。")
        }
        let w = CGFloat(width)
        let h = CGFloat(height)
        ctx.setFillColor(NSColor(background).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        for (image, tile) in zip(images, tiles(images.count)) {
            let rect = CGRect(x: tile.minX * w, y: (1 - tile.maxY) * h, width: tile.width * w, height: tile.height * h)
            let radius = min(corner, rect.width / 2, rect.height / 2)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
            ctx.draw(image, in: Self.fit(image.size, in: rect, fill: fill))
            ctx.restoreGState()
        }
        guard let image = ctx.makeImage() else { throw Failure("生成图片失败。") }
        return image
    }
}

@MainActor func exportPages(_ images: [CGImage], format: String, quality: Double = 0.9) {
    guard !images.isEmpty else { return }
    let batch = images.count > 1 && PictureType(rawValue: format) != nil
    let panel = NSSavePanel()
    panel.nameFieldStringValue = batch ? "SnowAir 图片" : "SnowAir.\(format)"
    if !batch, let type = UTType(filenameExtension: format) { panel.allowedContentTypes = [type] }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let output = temp.appendingPathComponent("out.\(format)")
        if let type = PictureType(rawValue: format) {
            if batch {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                for (i, image) in images.enumerated() {
                    let name = String(format: "%03d.", i + 1) + format
                    try type.encode(image, quality: quality).write(
                        to: url.appendingPathComponent(name), options: .withoutOverwriting)
                }
            } else {
                try type.encode(images[0], quality: quality).write(to: url, options: .atomic)
            }
        } else {
            if format == "pdf" {
                try Documents.pdf(images, to: output)
            } else {
                try Documents.slides(images, to: output, quality: quality)
            }
            try Data(contentsOf: output, options: .mappedIfSafe).write(to: url, options: .atomic)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    } catch { showError("导出失败", error.localizedDescription) }
}

private struct StudioGrid: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Canvas { ctx, size in
            for y in stride(from: CGFloat(12), to: size.height, by: 26) {
                for x in stride(from: CGFloat(12), to: size.width, by: 26) {
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)),
                        with: .color(.primary.opacity(0.13)))
                }
            }
        }.background(scheme == .dark ? Color(white: 0.095) : Color(white: 0.95))
    }
}

struct Studio: View {
    @State var images: [CGImage]
    @State private var layout = Montage()
    @State private var pageMode = false
    @State private var selection = 0
    @State private var quality = 0.9
    @State private var format = "png"
    @State private var origin: CGRect?
    @State private var locked = false
    @State private var layers = true
    @State private var pageMargin: CGFloat = 0
    @State private var pageColor = Color.white
    @State private var ratioLocked = false
    @State private var zoom: CGFloat = 1
    @State private var edits = [Montage]()
    @State private var redo = [Montage]()
    private func rememberLayout() {
        edits.append(layout)
        if edits.count > 32 { edits.removeFirst() }
        redo.removeAll()
    }
    private func undoLayout(_ forward: Bool) {
        if forward, let next = redo.popLast() {
            edits.append(layout)
            layout = next
        } else if !forward, let previous = edits.popLast() {
            redo.append(layout)
            layout = previous
        }
    }
    private var index: Int { min(selection, max(0, images.count - 1)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("添加图片或文档…") { perform { try add(Documents.choose()) } }
                Button("从剪贴板添加") {
                    if let image = Clip.read(.general)?.picture {
                        perform { try add([image]) }
                    } else {
                        showError("没有图片", "请先复制一张图片。")
                    }
                }
                Button {
                    layers.toggle()
                } label: {
                    EditorIcon("显示或隐藏缩略图", symbol: "square.3.layers.3d", side: 28, selected: layers)
                }.buttonStyle(.plain)
                Button {
                    zoom = 1
                } label: {
                    EditorIcon("适应窗口", symbol: "viewfinder", side: 28)
                }.buttonStyle(.plain)
                Slider(value: $zoom, in: 0.25...2).frame(width: 100)
                Text("\(Int(zoom*100))%").monospacedDigit().frame(width: 46)
                Spacer()
                Picker("", selection: $pageMode) {
                    Text("创作拼图").tag(false)
                    Text("合并文档").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 196)
            }.padding(14)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    GeometryReader { geo in
                        let size =
                            pageMode && !images.isEmpty
                            ? images[index].size : CGSize(width: layout.width, height: layout.height)
                        let rect = Montage.fit(
                            size, in: CGRect(origin: .zero, size: geo.size).insetBy(dx: 22, dy: 22), fill: false)
                        ScrollView([.horizontal, .vertical]) {
                            ZStack {
                                if images.isEmpty {
                                    ContentUnavailableView(
                                        "拖入图片或 PDF", systemImage: "photo.on.rectangle.angled",
                                        description: Text("拼接图片，或将多页文档导出为 PDF 和 PPTX"))
                                } else if pageMode {
                                    Image(decorative: images[index], scale: 1).resizable().scaledToFit()
                                        .padding(pageMargin * rect.width / max(1, size.width)).background(pageColor)
                                        .frame(width: rect.width * zoom, height: rect.height * zoom).shadow(radius: 4)
                                } else {
                                    ZStack(alignment: .topLeading) {
                                        layout.background
                                        ForEach(images.indices, id: \.self) { i in
                                            tile(i, in: CGSize(width: rect.width * zoom, height: rect.height * zoom))
                                        }
                                    }.frame(width: rect.width * zoom, height: rect.height * zoom).clipped().shadow(
                                        radius: 5)
                                }
                            }.frame(minWidth: geo.size.width, minHeight: geo.size.height)
                        }.defaultScrollAnchor(.center)
                    }.background(StudioGrid())
                        .overlay(alignment: .bottom) { quickTools.padding(.bottom, 12) }
                        .clipShape(.rect(cornerRadius: 15)).padding([.horizontal, .bottom], 12)
                    if layers && !images.isEmpty {
                        Divider()
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(images.indices, id: \.self) { i in
                                    Button {
                                        selection = i
                                    } label: {
                                        Image(decorative: images[i], scale: 1).resizable().scaledToFit().frame(
                                            width: 76, height: 56
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5).stroke(
                                                index == i ? Color.pine : .clear, lineWidth: 2))
                                    }.buttonStyle(.plain)
                                }
                            }.padding(10)
                        }.frame(height: 80)
                    }
                }
                Divider()
                inspector.frame(width: 245)
            }
        }.onChange(of: images.count) {
            edits.removeAll()
            redo.removeAll()
        }.frame(minWidth: 880, minHeight: 580).background(Color(nsColor: .windowBackgroundColor)).tint(.pine)
            .dropDestination(for: URL.self) { urls, _ in
                perform { try add(Documents.load(urls.filter(\.isFileURL))) }
                return true
            }
            .onChange(of: pageMode) { format = pageMode ? "pdf" : "png" }
    }
    private var quickTools: some View {
        HStack(spacing: 4) {
            Button {
                locked.toggle()
            } label: {
                EditorIcon("锁定位置", symbol: locked ? "lock.fill" : "lock.open", selected: locked)
            }
            Button {
                split(true)
            } label: {
                EditorIcon("左右分割", symbol: "rectangle.split.2x1")
            }.disabled(locked || pageMode)
            Button {
                split(false)
            } label: {
                EditorIcon("上下分割", symbol: "rectangle.split.1x2")
            }.disabled(locked || pageMode)
            Divider().frame(height: 19)
            ForEach([Brush.rect, .arrow, .pen, .text, .number, .mosaic, .blur, .highlight, .eraser], id: \.self) {
                brush in
                Button {
                    perform {
                        let image = try pageMode ? images[index] : layout.render(images)
                        SnowAir.shared.edit(image, brush: brush)
                    }
                } label: {
                    EditorIcon("打开标注 · " + brush.rawValue, brush.glyph)
                }
            }
            Divider().frame(height: 19)
            Button {
                undoLayout(false)
            } label: {
                EditorIcon("撤销布局", .undo)
            }.disabled(edits.isEmpty || pageMode)
            Button {
                undoLayout(true)
            } label: {
                EditorIcon("重做布局", symbol: "arrow.uturn.forward")
            }.disabled(redo.isEmpty || pageMode)
        }.buttonStyle(.plain).disabled(images.isEmpty).padding(5)
            .background(.regularMaterial, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.08)))
    }
    private func dimension(_ horizontal: Bool) -> Binding<Int> {
        Binding(
            get: { horizontal ? layout.width : layout.height },
            set: { raw in
                rememberLayout()
                let value = max(200, min(8000, raw))
                let aspect = Double(layout.width) / Double(layout.height)
                if horizontal {
                    layout.width = value
                    if ratioLocked { layout.height = min(8000, max(200, Int((Double(value) / aspect).rounded()))) }
                } else {
                    layout.height = value
                    if ratioLocked { layout.width = min(8000, max(200, Int((Double(value) * aspect).rounded()))) }
                }
            })
    }
    private func measure(_ label: String, _ value: Binding<CGFloat>, limit: CGFloat = 100) -> some View {
        HStack {
            Text(label).fixedSize()
            Slider(value: value, in: 0...limit, step: 1)
            TextField(
                label,
                value: Binding(
                    get: { Int(value.wrappedValue) }, set: { value.wrappedValue = max(0, min(limit, CGFloat($0))) }),
                format: .number.grouping(.never)
            )
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 43)
        }
    }
    func tile(_ i: Int, in size: CGSize) -> some View {
        let frames = layout.tiles(images.count)
        let f = frames[i]
        let w = f.width * size.width
        let h = f.height * size.height
        return Image(decorative: images[i], scale: 1).resizable().aspectRatio(contentMode: layout.fill ? .fill : .fit)
            .frame(width: w, height: h).clipShape(
                .rect(cornerRadius: layout.corner * size.width / CGFloat(layout.width))
            )
            .overlay(Rectangle().stroke(index == i ? Color.pine : .clear, lineWidth: 2)).contentShape(Rectangle())
            .onTapGesture { selection = i }
            .gesture(
                DragGesture().onChanged { drag in
                    guard !locked else { return }
                    selection = i
                    if origin == nil {
                        rememberLayout()
                        origin = f
                        layout.frames = frames
                        layout.layout = .free
                    }
                    var next = origin ?? f
                    next.origin.x = min(1 - f.width, max(0, next.minX + drag.translation.width / size.width))
                    next.origin.y = min(1 - f.height, max(0, next.minY + drag.translation.height / size.height))
                    layout.frames[i] = next
                }.onEnded { _ in origin = nil }
            )
            .position(x: f.midX * size.width, y: f.midY * size.height)
    }

    var inspector: some View {
        Form {
            if !pageMode {
                Section("画布") {
                    Picker("布局", selection: $layout.layout) {
                        ForEach(Montage.Layout.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    if layout.layout == .grid { Stepper("列数 \(layout.columns)", value: $layout.columns, in: 1...12) }
                    HStack {
                        TextField("宽", value: dimension(true), format: .number.grouping(.never)).labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        Button {
                            rememberLayout()
                            (layout.width, layout.height) = (layout.height, layout.width)
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }.help("交换宽高")
                        TextField("高", value: dimension(false), format: .number.grouping(.never)).labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        Button {
                            ratioLocked.toggle()
                        } label: {
                            Image(systemName: ratioLocked ? "lock.fill" : "lock.open")
                        }.help("锁定宽高比")
                    }
                    if layout.layout != .free {
                        measure("外边框", $layout.margin)
                        measure("间距", $layout.gap)
                    }
                    measure("圆角", $layout.corner, limit: 150)
                    ColorPicker("背景", selection: $layout.background)
                    Toggle("填满格子", isOn: $layout.fill)
                    Toggle("锁定位置", isOn: $locked)
                }
            }
            if pageMode {
                Section("页面") {
                    measure("外边框", $pageMargin)
                    ColorPicker("背景", selection: $pageColor)
                }
            }
            if !images.isEmpty {
                Section("第 \(index+1) / \(images.count) 张") {
                    HStack {
                        Button("前移") { swap(-1) }.disabled(index == 0)
                        Button("后移") { swap(1) }.disabled(index == images.count - 1)
                        Button("移除") {
                            images.remove(at: index)
                            layout.frames = []
                            selection = index
                        }
                    }
                    Menu("旋转与翻转") {
                        ForEach(Transform.allCases, id: \.self) { op in
                            Button(op.rawValue) { images[index] = op.apply(images[index]) }
                        }
                    }
                    if !pageMode && !locked {
                        HStack {
                            Button("缩小") { resize(0.9) }
                            Button("放大") { resize(1.1) }
                        }
                        HStack {
                            Button("左右分割") { split(true) }
                            Button("上下分割") { split(false) }
                        }
                    }
                    Button("替换当前图…") {
                        perform { if let image = try Documents.choose().first { images[index] = image } }
                    }
                }
            }
            Section("输出") {
                Picker("格式", selection: $format) {
                    ForEach(["png", "jpeg", "tiff", "heic", "pdf", "pptx"], id: \.self) { Text($0.uppercased()) }
                }
                if ["jpeg", "heic", "pptx"].contains(format) { Slider(value: $quality, in: 0.1...1) { Text("质量") } }
                Button(pageMode ? "导出全部页面…" : "导出拼图…") {
                    perform {
                        let output =
                            try pageMode
                            ? Documents.insetPages(images, margin: Int(pageMargin), color: NSColor(pageColor))
                            : [layout.render(images)]
                        exportPages(output, format: format, quality: quality)
                    }
                }.buttonStyle(.borderedProminent).disabled(images.isEmpty)
                Button("打开标注") {
                    perform { SnowAir.shared.edit(pageMode ? images[index] : try layout.render(images)) }
                }.disabled(images.isEmpty)
                if !pageMode {
                    Menu("按原尺寸拼接并标注") {
                        Button("纵向") { perform { SnowAir.shared.edit(try Images.combine(images)) } }
                        Button("横向") { perform { SnowAir.shared.edit(try Images.combine(images, vertical: false)) } }
                    }.disabled(images.isEmpty)
                }
            }
        }.formStyle(.grouped)
    }
    func split(_ vertical: Bool) {
        var frames = layout.tiles(images.count)
        var a = frames[index]
        guard min(a.width, a.height) > 0.035, images.count < 100 else { return }
        if vertical { a.size.width /= 2 } else { a.size.height /= 2 }
        frames[index] = a
        frames.insert(a.offsetBy(dx: vertical ? a.width : 0, dy: vertical ? 0 : a.height), at: index + 1)
        images.insert(images[index], at: index + 1)
        layout.frames = frames
        layout.layout = .free
        selection = index + 1
    }
    func resize(_ factor: CGFloat) {
        var frames = layout.tiles(images.count)
        rememberLayout()
        let f = frames[index]
        let w = max(0.025, min(f.width * factor, 1 - f.minX))
        let h = max(0.025, min(f.height * factor, 1 - f.minY))
        frames[index].size = CGSize(width: w, height: h)
        layout.frames = frames
        layout.layout = .free
    }
    func swap(_ offset: Int) {
        let i = index
        images.swapAt(i, i + offset)
        selection = i + offset
    }
    func add(_ more: [CGImage]) throws {
        guard (images + more).reduce(0, { $0 + $1.width * $1.height }) <= 64_000_000 else {
            throw Failure("请分批处理，图片像素总数上限为 6400 万。")
        }
        images += more
        layout.frames = []
    }
    func perform(_ action: () throws -> Void) {
        do { try action() } catch { showError("图片编辑", error.localizedDescription) }
    }
}

extension SnowAir {
    func studio(_ images: [CGImage] = []) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1020, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "轻雪 · 拼图与文档"
        window.contentView = NSHostingView(rootView: Studio(images: images))
        window.center()
        present(window)
    }
}
