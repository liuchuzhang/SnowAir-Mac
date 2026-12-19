import SwiftUI
import UniformTypeIdentifiers

struct Shot: Identifiable {
    let id = UUID()
    let image: CGImage
    let date = Date()
}

extension CGImage {
    var size: CGSize { CGSize(width: width, height: height) }
    var native: NSImage { NSImage(cgImage: self, size: size) }
}

@MainActor func outputURL(extension ext: String) throws -> URL {
    let folder = SnowAir.shared.folder
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
    let name = "SnowAir " + format.string(from: Date())
    return folder.appendingPathComponent(name).appendingPathExtension(ext)
}

@MainActor func copyImage(_ image: CGImage) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([image.native])
}

@MainActor @discardableResult func save(_ image: CGImage) -> Bool {
    do {
        let url = try outputURL(extension: "png")
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure("PNG 编码失败。")
        }
        try data.write(to: url, options: [.atomic])
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    } catch {
        alert("保存失败", error.localizedDescription)
        return false
    }
}

enum Images {
    static func canvas(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 60_000, height <= 60_000, width * height <= 64_000_000 else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // CGImage.cropping can retain a whole display surface for a tiny selection.
    static func detachedCrop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        guard let part = image.cropping(to: rect),
            let context = canvas(width: part.width, height: part.height)
        else { return nil }
        context.draw(part, in: CGRect(origin: .zero, size: part.size))
        return context.makeImage()
    }

    static func combine(_ parts: [CGImage], vertical: Bool = true) throws -> CGImage {
        let widths = parts.map(\.width)
        let heights = parts.map(\.height)
        let w = vertical ? widths.max() ?? 0 : widths.reduce(0, +)
        let h = vertical ? heights.reduce(0, +) : heights.max() ?? 0
        guard let context = canvas(width: w, height: h) else { throw Failure("合并后的图片过大，请减少图片数量或尺寸。") }
        var offset = 0
        for part in parts {
            let x = vertical ? (w - part.width) / 2 : offset
            let y = vertical ? h - offset - part.height : (h - part.height) / 2
            context.draw(part, in: CGRect(x: x, y: y, width: part.width, height: part.height))
            offset += vertical ? part.height : part.width
        }
        guard let result = context.makeImage() else { throw Failure("无法合并图片。") }
        return result
    }
}

extension SnowAir {
    func importImages() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "选择一张图片进行标注，或多选图片拼接。"
        guard panel.runModal() == .OK else { return }
        do {
            var parts = [CGImage]()
            for url in panel.urls.sorted(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }) {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let image = CGImageSourceCreateThumbnailAtIndex(
                        src, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 16_384,
                        ] as CFDictionary)
                else { throw Failure("无法读取 \(url.lastPathComponent)") }
                parts.append(image)
                guard parts.reduce(0, { $0 + $1.width * $1.height }) <= 64_000_000 else {
                    throw Failure("图片像素总数超过 6400 万。")
                }
            }
            if parts.count == 1 {
                edit(parts[0])
                return
            }
            let panel = NSAlert()
            panel.messageText = "拼接 \(parts.count) 张图片"
            panel.informativeText = "按文件名自然排序，保留原始比例。"
            for title in ["纵向拼接", "横向拼接", "取消"] { panel.addButton(withTitle: title) }
            let choice = panel.runModal()
            guard choice != .alertThirdButtonReturn else { return }
            edit(try Images.combine(parts, vertical: choice == .alertFirstButtonReturn))
        } catch { alert("打开失败", error.localizedDescription) }
    }

    func pin(_ image: CGImage) {
        let size = image.size
        let scale = min(1, 580 / size.width, 480 / size.height)
        let rect = CGRect(x: 0, y: 0, width: max(60, size.width * scale), height: max(45, size.height * scale))
        let window = Overlay(contentRect: rect, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.contentAspectRatio = size
        window.contentView = PinView(image)
        window.center()
        let p = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) {
            let frame = screen.visibleFrame
            window.setFrameOrigin(
                CGPoint(
                    x: max(frame.minX, min(p.x - rect.width / 2, frame.maxX - rect.width)),
                    y: max(frame.minY, min(p.y - rect.height / 2, frame.maxY - rect.height))))
        }
        present(window, activate: false)
    }
}

private final class PinView: NSView {
    let image: CGImage
    let preview: NSImage
    init(_ image: CGImage) {
        self.image = image
        preview = image.native
        super.init(frame: .zero)
        toolTip = "拖动移动 · 滚轮缩放 · 右键更多 · 双击关闭"
        menu = NSMenu()
        for (n, name) in ["复制", "保存", "标注", "识别文字", "半透明 / 不透明", "关闭贴图"].enumerated() {
            let item = menu!.addItem(withTitle: name, action: #selector(action(_:)), keyEquivalent: "")
            item.target = self
            item.tag = n
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { preview.draw(in: bounds) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.close() } else { window?.performDrag(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        let f = window.frame
        let factor = event.scrollingDeltaY > 0 ? 1.07 : 0.935
        let w = f.width * factor
        let h = f.height * factor
        if max(w, h) >= 60 && max(w, h) < 5000 {
            window.setFrame(CGRect(x: f.midX - w / 2, y: f.midY - h / 2, width: w, height: h), display: true)
        }
    }
    @objc func action(_ item: NSMenuItem) {
        switch item.tag {
        case 0: copyImage(image)
        case 1: save(image)
        case 2: SnowAir.shared.edit(image)
        case 3: SnowAir.shared.recognize(image)
        case 4: window?.alphaValue = window?.alphaValue == 1 ? 0.5 : 1
        default: window?.close()
        }
    }
}
