import CoreImage
import SwiftUI

enum Brush: String, CaseIterable {
    case move = "移动"
    case rect = "矩形"
    case oval = "椭圆"
    case polygon = "多边形"
    case star = "星形"
    case arrow = "箭头"
    case line = "线段"
    case pen = "画笔"
    case marker = "荧光笔"
    case laser = "渐隐画笔"
    case text = "文字"
    case number = "序号"
    case mosaic = "马赛克"
    case blur = "模糊"
    case patina = "包浆"
    case highlight = "高亮"
    case invert = "反色"
    case watermark = "水印"
    case cover = "遮挡"
    case eraser = "橡皮擦"
    case crop = "裁剪"
    var freehand: Bool { [.pen, .marker, .laser].contains(self) }
    var filter: Bool { [.blur, .mosaic, .invert, .patina].contains(self) }
}

struct StrokeStyleOptions {
    var filled = false
    var dashed = false
    var doubleArrow = false
    var sides = 5
    var strength: CGFloat = 12
    var alpha: CGFloat = 1
    var corner: CGFloat = 0
    var bold = true
    var italic = false
    var underline = false
    var font = "系统"
    var series = "数字"
    var angle: CGFloat = -25
}

struct Mark: Identifiable {
    let id = UUID()
    var brush: Brush
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""
    var style = StrokeStyleOptions()
    var effect: CGImage?
    var box: CGRect {
        let a = points[0]
        let b = points.last!
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    var hit: CGRect {
        if brush == .number { return box.insetBy(dx: -width * 5, dy: -width * 5) }
        if brush == .text || brush == .watermark {
            return CGRect(origin: points[0], size: (text as NSString).size(withAttributes: attributes))
        }
        if brush.freehand {
            return points.reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                .insetBy(dx: -width, dy: -width)
        }
        return box.insetBy(dx: -width, dy: -width)
    }
    var attributes: [NSAttributedString.Key: Any] {
        let size = max(12, width * 6)
        var font = NSFont(name: style.font, size: size) ?? NSFont.systemFont(ofSize: size)
        if style.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if style.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [
            .font: font, .foregroundColor: color.withAlphaComponent(style.alpha),
            .underlineStyle: style.underline ? 1 : 0,
        ]
    }
    static let renderer = CIContext(options: [.cacheIntermediates: false])
    mutating func prepare(on image: CGImage) {
        guard brush.filter, let cut = Images.detachedCrop(image, to: box.integral) else { return }
        let source = CIImage(cgImage: cut)
        let amount = style.strength
        let filtered: CIImage
        switch brush {
        case .mosaic:
            filtered = source.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: amount])
        case .blur:
            filtered = source.clampedToExtent().applyingFilter(
                "CIGaussianBlur", parameters: [kCIInputRadiusKey: amount])
        case .patina:
            filtered = source.applyingFilter("CIPhotoEffectProcess").applyingFilter(
                "CIColorControls",
                parameters: [kCIInputSaturationKey: 1 + amount / 28, kCIInputContrastKey: 1 + amount / 80])
        default: filtered = source.applyingFilter("CIColorInvert")
        }
        effect = Self.renderer.createCGImage(filtered, from: source.extent)
    }
    func draw() {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let a = points[0]
        let b = points.last!
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if style.dashed { path.setLineDash([width * 3, width * 2], count: 2, phase: 0) }
        color.withAlphaComponent(style.alpha).set()
        switch brush {
        case .pen, .laser, .marker:
            if brush == .marker {
                color.withAlphaComponent(0.35 * style.alpha).set()
                path.lineWidth = width * 4
            }
            path.move(to: a)
            for p in points.dropFirst() { path.line(to: p) }
            if points.count == 1 { NSBezierPath(ovalIn: box.insetBy(dx: -width / 2, dy: -width / 2)).fill() }
        case .rect: path.appendRoundedRect(box, xRadius: style.corner, yRadius: style.corner)
        case .oval: path.appendOval(in: box)
        case .star, .polygon:
            let n = style.sides * (brush == .star ? 2 : 1)
            for i in 0..<n {
                let theta = CGFloat(i) * 2 * .pi / CGFloat(n) - .pi / 2
                let r: CGFloat = brush == .star && i % 2 == 1 ? 0.22 : 0.5
                let p = CGPoint(x: box.midX + cos(theta) * box.width * r, y: box.midY + sin(theta) * box.height * r)
                if i == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.close()
        case .line, .arrow:
            path.move(to: a)
            path.line(to: b)
            if brush == .arrow {
                func tip(_ p: CGPoint, _ end: CGPoint) {
                    let angle = atan2(end.y - p.y, end.x - p.x)
                    let arrow = NSBezierPath()
                    arrow.lineWidth = width
                    arrow.lineJoinStyle = .round
                    arrow.lineCapStyle = .round
                    arrow.move(to: end)
                    for delta in [-0.48, 0.48] {
                        if !style.filled { arrow.move(to: end) }
                        arrow.line(
                            to: CGPoint(
                                x: end.x - width * 5 * cos(angle + delta), y: end.y - width * 5 * sin(angle + delta)))
                    }
                    if style.filled {
                        arrow.close()
                        arrow.fill()
                    }
                    arrow.stroke()
                }
                tip(a, b)
                if style.doubleArrow { tip(b, a) }
            }
        case .text, .watermark:
            if brush == .watermark {
                let ctx = NSGraphicsContext.current?.cgContext
                ctx?.translateBy(x: a.x, y: a.y)
                ctx?.rotate(by: style.angle * .pi / 180)
                ctx?.setAlpha(0.42)
                (text as NSString).draw(at: .zero, withAttributes: attributes)
            } else {
                (text as NSString).draw(at: a, withAttributes: attributes)
            }
            return
        case .number:
            let r = width * 4.7
            path.appendOval(in: box.insetBy(dx: -r, dy: -r))
            path.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: width * 5.2),
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(
                at: CGPoint(x: a.x - size.width / 2, y: a.y - size.height / 2), withAttributes: attrs)
            return
        case .highlight:
            color.withAlphaComponent(0.25 * style.alpha).setFill()
            box.fill()
            path.appendRect(box)
        case .cover:
            color.withAlphaComponent(1).setFill()
            box.fill()
            return
        case .crop, .invert, .mosaic, .blur, .patina:
            if let effect {
                effect.native.draw(
                    in: box, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                return
            }
            NSColor.systemGreen.setStroke()
            path.setLineDash([6, 4], count: 2, phase: 0)
            path.lineWidth = 2
            path.appendRect(box)
        case .move, .eraser: return
        }
        if style.filled && [.rect, .oval, .star, .polygon].contains(brush) { path.fill() }
        path.stroke()
    }
}

struct StrokeOptions: View {
    @ObservedObject var model: Drawing
    var body: some View {
        Form {
            Toggle("填充", isOn: $model.style.filled)
            Toggle("虚线", isOn: $model.style.dashed)
            Toggle("双箭头", isOn: $model.style.doubleArrow)
            Stepper("角数 \(model.style.sides)", value: $model.style.sides, in: 3...16)
            Slider(value: $model.style.corner, in: 0...80) { Text("圆角") }
            Slider(value: $model.style.strength, in: 3...64) { Text("滤镜强度") }
            Slider(value: $model.style.alpha, in: 0.1...1) { Text("不透明度") }
            Picker("序号", selection: $model.style.series) { ForEach(["数字", "字母", "表情"], id: \.self) { Text($0) } }
            Picker("字体", selection: $model.style.font) {
                Text("系统").tag("系统")
                ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) { Text($0) }
            }
            HStack {
                Toggle("粗体", isOn: $model.style.bold)
                Toggle("斜体", isOn: $model.style.italic)
                Toggle("下划线", isOn: $model.style.underline)
            }
            Slider(value: $model.style.angle, in: -90...90) { Text("水印角度") }
        }.padding(18).frame(width: 320)
    }
}

extension Brush {
    static var ordered: [Brush] {
        var result = [Brush]()
        for value in prefs.stringArray(forKey: "order") ?? [] {
            if let brush = Brush(rawValue: value), !result.contains(brush) { result.append(brush) }
        }
        return result + allCases.filter { !result.contains($0) }
    }
    var letter: String {
        let defaults: [Brush: String] = [
            .move: "V", .pen: "P", .rect: "R", .oval: "O", .text: "T", .arrow: "A", .number: "N", .marker: "H",
            .mosaic: "M", .eraser: "E", .crop: "C", .blur: "B", .line: "L", .watermark: "W",
        ]
        return prefs.dictionary(forKey: "editorKeys")?[rawValue] as? String ?? defaults[self] ?? ""
    }
}
