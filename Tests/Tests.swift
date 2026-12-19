import SwiftUI

@main
enum Tests {
    static func check(_ ok: Bool, _ name: String) {
        guard ok else { fatalError("Failed: " + name) }
        print("✓", name)
    }

    static func pattern() -> CGImage {
        let ctx = Images.canvas(width: 360, height: 800)!
        for y in 0..<800 {
            let level = CGFloat((y * 31 + y * y * 13 + y / 7) % 251) / 255
            ctx.setFillColor(CGColor(gray: level, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: 360, height: 1))
        }
        return ctx.makeImage()!
    }

    @MainActor static func snapshot(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])!
        try data.write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
        check(data.count > 8000, name)
    }

    @MainActor static func main() throws {
        let sample = pattern()
        let a = sample.cropping(to: CGRect(x: 0, y: 0, width: 360, height: 400))!
        let b = sample.cropping(to: CGRect(x: 0, y: 137, width: 360, height: 400))!
        let c = sample.cropping(to: CGRect(x: 0, y: 310, width: 360, height: 400))!
        let first = try RowSample(a)
        check(first.shift(to: first) == 0, "静止画面不重复追加")
        check(try first.shift(to: RowSample(b)) == 137, "长截图重叠 263 行")
        check(try first.shift(to: RowSample(c)) == nil, "拒绝重叠过少的画面")
        let strip = b.cropping(to: CGRect(x: 0, y: 263, width: 360, height: 137))!
        let combined = try Images.combine([a, strip])
        check(
            try RowSample(combined).pixels
                == RowSample(sample.cropping(to: CGRect(x: 0, y: 0, width: 360, height: 537))!).pixels, "拼接顺序与接缝")
        let wide = try Images.combine([a, b], vertical: false)
        check(wide.width == 720 && wide.height == 400, "横向拼图")
        check(Images.canvas(width: 60_000, height: 60_000) == nil, "像素预算")
        check(
            Display.pixels(
                CGRect(x: 120, y: 40, width: 101, height: 93), in: CGSize(width: 1440, height: 900), width: 2880,
                height: 1800) == CGRect(x: 240, y: 80, width: 202, height: 186), "Retina 坐标")
        check(Set(Tool.allCases.map(\.info.code)).count == Tool.allCases.count, "快捷键唯一")
        let model = Drawing(a)
        model.marks = [
            Mark(brush: .cover, points: [CGPoint(x: 10, y: 12), CGPoint(x: 40, y: 48)], color: .red, width: 4)
        ]
        let result = model.render()!
        let bitmap = NSBitmapImageRep(cgImage: result)
        let red = bitmap.colorAt(x: 20, y: 20)!.usingColorSpace(.deviceRGB)!
        check(red.redComponent > 0.95 && red.blueComponent < 0.1, "标注坐标及颜色")
        model.marks.append(
            Mark(brush: .crop, points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 130)], color: .red, width: 3))
        check(model.render()?.size == CGSize(width: 90, height: 120), "裁剪尺寸")
        model.undo()
        check(model.render()?.size == a.size, "撤销裁剪")
        model.redo()
        check(model.render()?.size == CGSize(width: 90, height: 120), "重做裁剪")
        let app = SnowAir.shared
        for _ in 0..<24 { app.remember(pattern()) }
        check(app.history.count == 20, "历史条数上限")
        app.history.removeAll()
        guard CommandLine.arguments.contains("--ui") else { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        app.active = Set(Tool.allCases)
        app.permission = false
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 890, height: 600), styleMask: [.borderless], backing: .buffered,
            defer: false)
        let hub = NSHostingView(rootView: Hub(app: app))
        window.contentView = hub
        for (style, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: style)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            try snapshot(hub, name)
        }
        for page in [Page.settings, .clipboard] {
            app.page = page
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            try snapshot(hub, page.rawValue)
        }
        let ctx = Images.canvas(width: 800, height: 420)!
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 420))
        let white = Drawing(ctx.makeImage()!)
        white.marks = [
            Mark(brush: .text, points: [CGPoint(x: 100, y: 124)], color: .black, width: 8, text: "SnowAir 2026"),
            Mark(
                brush: .rect, points: [CGPoint(x: 80, y: 108), CGPoint(x: 468, y: 202)], color: .systemGreen, width: 4),
            Mark(
                brush: .arrow, points: [CGPoint(x: 610, y: 280), CGPoint(x: 485, y: 163)], color: .systemRed, width: 6),
        ]
        let editor = NSHostingView(rootView: Editor(model: white))
        window.contentView = editor
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        try snapshot(editor, "editor")
        let annotated = white.render()!
        try NSBitmapImageRep(cgImage: annotated).representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: ".build/export.png"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        Clip.text("SnowAir").write(to: board)
        check(Clip.read(board)?.title == "SnowAir", "独立剪贴板读写")
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        check(Clip.read(board) == nil, "忽略保密标记")
        Clip.image(annotated).write(to: board)
        if case .image(let copy) = Clip.read(board) {
            check(copy.size == annotated.size, "剪贴板图片分辨率")
        } else {
            throw Failure("剪贴板图片读取失败")
        }
        let text = try Recognition.read(annotated)
        check(text.contains("2026"), "Vision 识别导出文字")
        let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("SnowAir-macOS".utf8)])!
        let output = qr.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let code = CIContext().createCGImage(output, from: output.extent)!
        check(try Recognition.read(code).contains("SnowAir-macOS"), "二维码识别")
    }
}
