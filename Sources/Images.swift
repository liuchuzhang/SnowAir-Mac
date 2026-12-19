import SwiftUI
import UniformTypeIdentifiers

struct Shot: Identifiable {
    var id = UUID()
    let image: CGImage
    var date = Date()
    var tag = ""
    var favorite = false
}

extension CGImage {
    var size: CGSize { CGSize(width: width, height: height) }
    var native: NSImage { NSImage(cgImage: self, size: size) }
}

func fileStem(_ date: Date, pattern: String) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = String(pattern.prefix(96))
    let name = format.string(from: date).replacingOccurrences(of: "/", with: "-").replacingOccurrences(
        of: ":", with: ".")
    return "SnowAir " + String(name.prefix(48))
}
@MainActor func outputURL(extension ext: String) throws -> URL {
    let folder = SnowAir.shared.folder
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = fileStem(Date(), pattern: Preferences.value("nameFormat"))
    var i = 0
    while true {
        let url = folder.appendingPathComponent(name + (i == 0 ? "" : " (\(i))")).appendingPathExtension(ext)
        if !FileManager.default.fileExists(atPath: url.path) { return url }
        i += 1
    }
}
@MainActor func writeImage(_ image: CGImage) throws -> URL {
    let format = PictureType(rawValue: Preferences.value("imageType")) ?? .png
    let url = try outputURL(extension: format.rawValue)
    try format.encode(image, quality: prefs.double(forKey: "quality")).write(to: url, options: .withoutOverwriting)
    return url
}
@MainActor func copyImage(_ image: CGImage) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([image.native])
}

@MainActor @discardableResult func save(_ image: CGImage) -> Bool {
    do {
        let url = try writeImage(image)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    } catch {
        showError("保存失败", error.localizedDescription)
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
        do {
            let pages = try Documents.choose()
            if pages.count == 1 { edit(pages[0]) } else if !pages.isEmpty { studio(pages) }
        } catch { showError("打开失败", error.localizedDescription) }
    }

    @discardableResult func pin(_ image: CGImage, source: Clip? = nil, mirror: Bool = false) -> PinView {
        if !mirror {
            if lastPins.first !== image {
                pinDate = Date()
                lastPins.insert(image, at: 0)
                var size = 0
                lastPins = Array(
                    lastPins.prefix(10).prefix {
                        size += $0.bytesPerRow * $0.height
                        return size < 96_000_000 || lastPins.first === $0
                    })
            }
            if prefs.bool(forKey: "autoPinOCR") { recognize(image) }
        }
        let size = image.size
        let scale =
            min(1, 580 / size.width, 480 / size.height) * CGFloat(max(25, min(200, prefs.integer(forKey: "pinScale"))))
            / 100
        let rect = CGRect(x: 0, y: 0, width: max(60, size.width * scale), height: max(45, size.height * scale))
        let window = Overlay(contentRect: rect, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.contentAspectRatio = size
        let pin = PinView(image, source: source)
        window.contentView = pin
        window.alphaValue = max(0.15, min(1, prefs.double(forKey: "pinOpacity")))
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
        return pin
    }
}
