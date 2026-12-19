import AVFoundation
import AppKit
import CryptoKit
import PDFKit
import SwiftUI

extension Tests {
    @MainActor static func featureTests(_ a: CGImage, _ b: CGImage) throws {
        let temp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/fixtures")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        check(Tool.windowMirror.picksWindow && Tool.window.picksWindow && !Tool.mirror.picksWindow, "窗口和区域镜像选区分流")
        check(
            DeviceVolume.level(0.99, up: true) == 1 && DeviceVolume.level(0.03, up: false) == 0
                && DeviceVolume.level(0.5, up: true) == 0.5625, "音量步进与边界（仅计算）")
        let vertical = try Recognition.horizontalText(a, columns: 2, rows: 4, rtl: true)
        check(vertical.width == a.width * 2 && vertical.height == a.height / 2, "竖排中文转横排")
        let twoColumns = try Images.combine([a, b], vertical: false)
        let reordered = try Recognition.horizontalText(twoColumns, columns: 2, rows: 2, rtl: true)
        for (index, source) in [b, a].enumerated() {
            let upper = source.cropping(to: CGRect(x: 0, y: 0, width: 360, height: 200))!
            let lower = source.cropping(to: CGRect(x: 0, y: 200, width: 360, height: 200))!
            let expected = try Images.combine([upper, lower], vertical: false)
            let actual = reordered.cropping(to: CGRect(x: 0, y: index * 200, width: 720, height: 200))!
            check(try RowSample(actual).pixels == RowSample(expected).pixels, "竖排从右到左逐字重排第\(index+1)列")
        }
        let rotated = try Recognition.straighten(a, degrees: 12)
        check(rotated.width > a.width && rotated.height > a.height, "倾斜文本校正保留四角")
        let margin = try Documents.insetPages([a, b], margin: 20, color: .white)
        check(
            margin.count == 2 && margin.first?.size == CGSize(width: a.width + 40, height: a.height + 40), "文档合并添加页面外边框"
        )
        var clicks = CardClick()
        let id = UUID()
        let time = Date()
        check(!clicks.shouldOutput(id, double: true, now: time, interval: 0.5) && clicks.preview == id, "双击模式单击预览")
        check(
            clicks.shouldOutput(id, double: true, now: time.addingTimeInterval(0.1), interval: 0.5)
                && clicks.preview == nil, "双击同一条目输出")
        check(clicks.shouldOutput(id, double: false, interval: 0.5), "单击直接输出")
        let combined = Clip.mixed("<测试&>", a, imageFirst: true)
        check(
            combined.parts(for: .single).first?.picture != nil && combined.parts(for: .double).last?.title == "<测试&>",
            "图文按复制顺序连续输出")
        check(combined.parts(for: .merged).count == 1 && combined.parts(for: .doubleMerged).count == 1, "两种合并模式只输出一次")
        let html = try Clip.html(combined.parts(for: .single))
        check(
            html.contains("data:image/png;base64,")
                && html.hasSuffix("<div style=\"white-space:pre-wrap\">&lt;测试&amp;&gt;</div>"), "图文富文本编码及转义")
        var history = Record(group: "clip")
        try history.set(combined)
        check(
            history.clip?.picture?.size == a.size && history.clip?.parts(for: .single).last?.title == "<测试&>",
            "图文记录往返保留顺序")
        var trail = CaptureTrail()
        let first = CaptureTrail.Frame(id: UUID(), screenID: 1, image: a, rect: CGRect(x: 1, y: 1, width: 3, height: 3))
        let second = CaptureTrail.Frame(
            id: UUID(), screenID: 1, image: b, rect: CGRect(x: 0, y: 1, width: 3, height: 3))
        trail.add(first, limit: 0)
        check(trail.frames.isEmpty, "回溯默认关闭时不保留整屏画面")
        trail.add(first, limit: 1)
        trail.add(second, limit: 1)
        check(trail.frames.map(\.id) == [second.id], "回溯按上限淘汰旧图")
        trail.prune([first.id])
        check(trail.frames.isEmpty, "删除历史同步释放回溯画面")
        let jpg = temp.appendingPathComponent("01.jpeg")
        try PictureType.jpeg.encode(a, quality: 0.88).write(to: jpg)
        let pages = try Documents.load([jpg])
        check(pages.first?.size == a.size, "JPEG 质量编码和读取")
        let pdf = temp.appendingPathComponent("out.pdf")
        try Documents.pdf([a, b], to: pdf)
        let doc = PDFDocument(url: pdf)
        check(doc?.pageCount == 2 && doc?.page(at: 0)?.bounds(for: .mediaBox).size == a.size, "PDF 页数和尺寸")
        check(try Documents.load([pdf]).count == 2, "重新导入多页 PDF")
        let tiff = temp.appendingPathComponent("02.tiff")
        try PictureType.tiff.encode(b).write(to: tiff)
        check(try Documents.load([tiff]).first?.size == b.size, "TIFF 编码与导入")
        let deck = temp.appendingPathComponent("out.pptx")
        try Documents.slides([a, b], to: deck, quality: 0.85)
        let pptx = try Data(contentsOf: deck)
        check(
            pptx.starts(with: [0x50, 0x4b]) && pptx.range(of: Data("ppt/slides/slide2.xml".utf8)) != nil,
            "原版 PPTX 写入器跨平台导出")
        var layout = Montage()
        layout.width = 720
        layout.height = 400
        layout.margin = 0
        layout.gap = 0
        layout.corner = 0
        let grid = try layout.render([a, b])
        check(grid.size == CGSize(width: 720, height: 400), "网格拼图尺寸")
        check(
            try RowSample(Images.detachedCrop(grid, to: CGRect(x: 360, y: 0, width: 360, height: 400))!).pixels
                == RowSample(b).pixels, "拼图图层排序")
        layout.layout = .free
        layout.frames = [CGRect(x: 0, y: 0, width: 0.7, height: 0.3), CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.5)]
        check(layout.tiles(2) == layout.frames, "自定义分割位置")
        check(Transform.right.apply(a).size == CGSize(width: a.height, height: a.width), "旋转宽高")
        check(try RowSample(Transform.left.apply(Transform.right.apply(a))).pixels == RowSample(a).pixels, "旋转还原")
        let key = SymmetricKey(size: .bits256)
        var note = Record(group: "clip", tag: "实验", favorite: true)
        try note.set(.text("测试文本"))
        var shot = Record(group: "shot")
        try shot.set(.image(a))
        let encoded = try Vault.seal([note, shot], key: key)
        let decoded = try Vault.open(encoded, key: key)
        check(
            decoded.count == 2 && decoded[0].favorite && decoded[0].clip?.title == "测试文本"
                && decoded[1].clip?.thumbnail?.size == a.size, "加密历史往返")
        check(!Record.retained(Date(timeIntervalSinceNow: -100000), days: 1), "历史保留天数")
        let clipboard = ClipStore()
        clipboard.add(.text("#AABBCC"))
        clipboard.items[0].favorite = true
        clipboard.add(.text("#AABBCC"))
        check(
            clipboard.items.count == 1 && clipboard.items[0].favorite && clipboard.items[0].clip.kind == "色值",
            "去重保留收藏与色值分类")
        check(Clip.text("https://example.org").kind == "链接", "链接分类")
        check(Tool.codes.count == Tool.letters.count && Set(Tool.codes).count == Tool.letters.count, "按键映射")
        check(Set(Tool.allCases.map(\.info.entry)).count == Tool.allCases.count, "命令行入口唯一")
        check(NSColor.red.hex == "#FF0000", "屏幕取色输出")
        let model = Drawing(a)
        for tool in Brush.allCases
        where ![Brush.laser, .eraser, .move, .crop, .text, .number, .watermark].contains(tool) {
            var mark = Mark(
                brush: tool, points: [CGPoint(x: 20, y: 20), CGPoint(x: 240, y: 255)], color: .red, width: 6)
            mark.prepare(on: a)
            if tool.filter { check(mark.effect != nil, "滤镜 " + tool.rawValue) }
            model.add(mark)
            check(model.render()?.size == a.size, tool.rawValue + "导出")
        }
        let count = model.marks.count
        model.clear()
        model.undo()
        check(model.marks.count == count, "清空与撤销")
    }
    // Opt-in because this briefly orders the actual panels on a connected display.
    // Only inspect windows owned by this test process. No capture stream is started.
    @MainActor static func overlayTests() throws {
        guard let screen = NSScreen.main else { throw Failure("没有可用的显示器") }
        let area = CGRect(x: 50, y: 85, width: 310, height: 180)
        let controls = RecordingControls()
        defer { controls.close() }
        controls.begin(screen, rect: area)
        controls.resume()
        guard let outline = NSApp.windows.first(where: { $0.contentView is RecordingOutline }),
            let view = outline.contentView as? RecordingOutline
        else { throw Failure("未找到录制框") }
        check(
            outline.isVisible && outline.frame == RecordingOutline.frame(for: area, on: screen.frame),
            "录制框窗口实际位置与选区一致")
        let ids = controls.excludedWindowIDs
        check(ids.count == 2 && ids.contains(CGWindowID(outline.windowNumber)), "录制框和工具栏均有排除窗口 ID")
        controls.paused()
        check(view.paused && outline.isVisible && controls.excludedWindowIDs == ids, "暂停时保留同一选框和工具栏")
        controls.resume()
        controls.hidePanel()
        check(
            !view.paused && outline.isVisible && controls.excludedWindowIDs == [CGWindowID(outline.windowNumber)],
            "继续后隐藏工具栏仍保留录制框")
        controls.close()
        check(!outline.isVisible && controls.excludedWindowIDs.isEmpty, "停止后关闭录制框及浮窗")
    }

    @MainActor static func recordingUITests() throws {
        let panel = RecordingOutline.panel(frame: CGRect(x: 180, y: 190, width: 420, height: 240))
        defer { panel.close() }
        guard let outline = panel.contentView as? RecordingOutline else { throw Failure("未创建选框") }
        check(
            panel.ignoresMouseEvents && !panel.isOpaque && !panel.hidesOnDeactivate && !panel.hasShadow,
            "录制框透明、穿透鼠标且切换窗口后保留")
        for paused in [false, true] {
            outline.paused = paused
            let bitmap = outline.bitmapImageRepForCachingDisplay(in: outline.bounds)!
            outline.cacheDisplay(in: outline.bounds, to: bitmap)
            let points = [(0.5, 0.5), (0.8, 0.3)]
            check(
                points.allSatisfy { x, y in
                    bitmap.colorAt(x: Int(Double(bitmap.pixelsWide) * x), y: Int(Double(bitmap.pixelsHigh) * y))?
                        .alphaComponent == 0
                }, "选框内部透明 · " + (paused ? "暂停" : "录制"))
            let colors = (0..<bitmap.pixelsWide).compactMap {
                bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
            }
            check(
                colors.contains {
                    $0.alphaComponent > 0.5
                        && (paused ? $0.redComponent > $0.greenComponent : $0.greenComponent > $0.redComponent)
                }, paused ? "暂停提示为橙色" : "录制提示为绿色")
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: ".build/outline-" + (paused ? "paused" : "active") + ".png"))
        }
        let controller = RecordingControls()
        let bar = NSHostingView(rootView: RecordingBar(controls: controller))
        let host = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: bar.fittingSize.width, height: bar.fittingSize.height),
            styleMask: .borderless, backing: .buffered, defer: false)
        host.contentView = bar
        try snapshot(bar, "recording-bar")
        controller.paused()
        check(controller.isPaused, "暂停后保留录制工具栏")
        controller.resume()
        check(!controller.isPaused, "继续后恢复录制状态")
        controller.close()
        var invoked = [ShotAction]()
        let options = RecordingOptions(animated: false, audio: true, mic: false)
        let toolbar = CaptureToolbar(width: 800, liveArea: true, recording: options) { invoked.append($0) }
        let sound = toolbar.buttons.filter { $0.command == .speaker || $0.command == .microphone }
        check(sound.map(\.selected) == [true, false], "录屏准备栏显示声音开关")
        toolbar.configureRecording(RecordingOptions(animated: true))
        check(sound.allSatisfy { !$0.isEnabled }, "动图不启用声音")
        toolbar.configureRecording(options)
        toolbar.buttons.first { $0.command == .startVideo }?.performClick(nil)
        check(invoked == [.startVideo] && sound.allSatisfy(\.isEnabled), "切回视频后由播放键开始录制")
    }
    static func movieTests() async throws {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/fixtures")
        let first = folder.appendingPathComponent("source.mp4")
        let target = folder.appendingPathComponent(UUID().uuidString + ".mp4")
        try await Movie.join([first, first], to: target)
        let asset = AVURLAsset(url: target)
        let duration = try await asset.load(.duration)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audio = audioTracks.first else { throw Failure("合并后缺少音频轨道") }
        let audioRange = try await audio.load(.timeRange)
        check(abs(audioRange.duration.seconds - 2) < 0.1, "分段录制合并后保留完整音轨")
        check(abs(duration.seconds - 2) < 0.1, "暂停后两段视频合并")
        for ext in ["gif", "png", "webp"] {
            if ext == "webp" && Movie.ffmpeg == nil { continue }
            let url = target.deletingPathExtension().appendingPathExtension(ext)
            try await Movie.animation(target, to: url, fps: 5, limit: 320)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure("无法解码 " + ext) }
            check(CGImageSourceGetCount(src) == 10, "动图帧数 " + ext)
        }
    }
}
