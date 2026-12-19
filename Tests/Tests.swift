import Carbon.HIToolbox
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

    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--movie") {
            try await movieTests()
            return
        }
        try runTests()
    }
    @MainActor static func runTests() throws {
        Preferences.register()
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
        let defaults = Tool.allCases.filter { $0.defaultMapping.1 != "关闭" }
        check(Set(defaults) == [.area, .record, .board, .clipboard, .translate], "默认只注册五个全局快捷键")
        check(
            Tool.area.defaultMapping == ("无", "F1") && Tool.record.defaultMapping == ("无", "F2")
                && Tool.board.defaultMapping == ("无", "F3"), "F1 截图、F2 录屏、F3 白板")
        check(Tool.clipboard.defaultMapping == ("⌥", "V") && Tool.translate.defaultMapping == ("⌥", "C"), "Option 快捷键")
        check(
            Tool.area.mapping(overrides: ["capture": "⌘⇧/A"]) == ("⌘⇧", "A")
                && Tool.record.mapping(overrides: ["video": "无/关闭"]) == ("无", "关闭"), "保留已自定义和已关闭的快捷键")
        check(Tool.area.mapping(overrides: ["ocr": "无/F1"]).1 == "关闭", "升级后让自定义绑定优先")
        for (tool, key, modifier) in [
            (Tool.area, kVK_F1, 0), (.record, kVK_F2, 0), (.board, kVK_F3, 0), (.clipboard, kVK_ANSI_V, optionKey),
            (.translate, kVK_ANSI_C, optionKey),
        ] {
            let binding = Tool.binding(for: tool.defaultMapping)
            check(binding?.0 == UInt32(key) && binding?.1 == UInt32(modifier), "全局键码和修饰键 · " + tool.info.title)
        }
        let model = Drawing(a)
        model.marks = [
            Mark(brush: .cover, points: [CGPoint(x: 10, y: 12), CGPoint(x: 40, y: 48)], color: .red, width: 4)
        ]
        let result = model.render()!
        let bitmap = NSBitmapImageRep(cgImage: result)
        let red = bitmap.colorAt(x: 20, y: 20)!.usingColorSpace(.deviceRGB)!
        check(red.redComponent > 0.95 && red.blueComponent < 0.1, "标注坐标及颜色")
        model.add(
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
        try featureTests(a, b)
        guard CommandLine.arguments.contains("--ui") else { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        app.active = Set(Tool.allCases.filter { $0.binding != nil })
        app.permission = false
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 890, height: 600), styleMask: [.borderless], backing: .buffered,
            defer: false)
        var invoked = [ShotAction]()
        let toolbar = CaptureToolbar(width: 890, liveArea: true) { invoked.append($0) }
        let limited = CaptureToolbar(width: 550, liveArea: false) { _ in }
        check(
            toolbar.buttons.allSatisfy {
                $0.image != nil && $0.title.isEmpty && $0.toolTip != nil && $0.command.glyph.path != nil
            }, "选区工具栏全部采用原版图标和悬停说明")
        check(Brush.allCases.allSatisfy { $0.glyph.path != nil }, "标注图标资源完整")
        check(
            limited.frame.width <= 550 && limited.buttons.allSatisfy { $0.isEnabled != $0.command.needsLiveArea },
            "窄屏与回溯限制")
        check(
            limited.buttons.allSatisfy { toolbarItem in
                let p = CGPoint(x: toolbarItem.frame.midX, y: toolbarItem.frame.midY)
                return limited.pointer(at: p) == (toolbarItem.isEnabled ? NSCursor.pointingHand : NSCursor.arrow)
            }, "工具栏悬停手形与禁用箭头")
        check(toolbar.buttons.suffix(3).map(\.command) == [.save, .cancel, .copy], "原版保存、取消、完成顺序")
        for button in toolbar.buttons { button.performClick(nil) }
        check(invoked == toolbar.buttons.map(\.command), "各图标独立响应点击")
        let toolbarHost = NSView(frame: NSRect(x: 0, y: 0, width: 890, height: 600))
        window.contentView = toolbarHost
        toolbarHost.addSubview(toolbar)
        toolbar.setFrameOrigin(NSPoint(x: 24, y: 28))
        for (style, name) in [(NSAppearance.Name.aqua, "toolbar-light"), (.darkAqua, "toolbar-dark")] {
            window.appearance = NSAppearance(named: style)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            try snapshot(toolbar, name)
        }
        let hub = NSHostingView(rootView: Hub(app: app))
        window.contentView = hub
        for (style, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: style)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            try snapshot(hub, name)
        }
        for page in [Page.settings, .clipboard, .more, .history] {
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
        let studio = NSHostingView(rootView: Studio(images: [a, b, annotated]))
        window.contentView = studio
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        try snapshot(studio, "studio")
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
        let code = try Recognition.code("SnowAir-macOS")
        check(try Recognition.read(code).contains("SnowAir-macOS"), "二维码识别")
    }
}
