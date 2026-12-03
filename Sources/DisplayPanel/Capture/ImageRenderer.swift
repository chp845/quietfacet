import AppKit
import FinderGroupChannel
import ImageIO
import UniformTypeIdentifiers

enum MarkTool: Int, CaseIterable {
    case select, rectangle, ellipse, line, arrow, pen, mosaic, text, number, highlight

    var icon: String {
        ["cursorarrow", "rectangle", "circle", "line.diagonal", "arrow.up.right", "pencil.tip",
         "square.grid.3x3.fill", "textformat", "1.circle", "viewfinder"][rawValue]
    }

    func title(_ language: InterfaceLanguage) -> String {
        let names = [("选择", "Select"), ("矩形", "Rectangle"), ("椭圆", "Ellipse"), ("直线", "Line"),
                     ("箭头", "Arrow"), ("画笔", "Pen"), ("马赛克", "Mosaic"), ("文字", "Text"),
                     ("步骤序号", "Number"), ("局部高亮", "Highlight")]
        return language.text(names[rawValue].0, names[rawValue].1)
    }
}

struct CaptureMark {
    var tool: MarkTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""

    var box: CGRect {
        guard let first = points.first else { return .zero }
        if tool == .text || tool == .number {
            let font = NSFont.systemFont(ofSize: max(13, width * 3.5), weight: .semibold)
            let size = (text as NSString).size(withAttributes: [.font: font])
            return CGRect(x: first.x, y: first.y, width: max(size.width + 14, 24), height: max(size.height + 8, 23))
        }
        return points.reduce(CGRect(origin: first, size: .zero)) { r, p in
            CGRect(x: min(r.minX, p.x), y: min(r.minY, p.y),
                   width: max(r.maxX, p.x) - min(r.minX, p.x),
                   height: max(r.maxY, p.y) - min(r.minY, p.y))
        }
    }
}

struct CaptureRender {
    let image: CGImage
    let frame: CGRect
    var selection: CGRect
    var marks: [CaptureMark] = []
    var radius: CGFloat = 0
    var shadow = false

    var scaleX: CGFloat { CGFloat(image.width) / frame.width }
    var scaleY: CGFloat { CGFloat(image.height) / frame.height }

    var pixels: CGRect {
        let minX = (selection.minX * scaleX).rounded()
        let minY = (selection.minY * scaleY).rounded()
        let maxX = (selection.maxX * scaleX).rounded()
        let maxY = (selection.maxY * scaleY).rounded()
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }
}

@MainActor
enum ImageRenderer {
    static func render(_ snapshot: CaptureRender) throws -> CGImage {
        let pixelRect = snapshot.pixels
        guard !pixelRect.isNull, !pixelRect.isEmpty, pixelRect.width <= 16000, pixelRect.height <= 16000,
              pixelRect.width * pixelRect.height <= 65_000_000 else { throw ScreenCaptureError.invalidFrame }
        let margin = snapshot.shadow ? Int(ceil(25 * max(snapshot.scaleX, snapshot.scaleY))) : 0
        let width = Int(pixelRect.width) + 2 * margin
        let height = Int(pixelRect.height) + 2 * margin
        guard let context = bitmap(width: width, height: height) else { throw ScreenCaptureError.cannotEncode }
        context.translateBy(x: CGFloat(margin) - pixelRect.minX, y: CGFloat(margin) - pixelRect.minY)
        context.scaleBy(x: snapshot.scaleX, y: snapshot.scaleY)
        let rect = CGRect(x: pixelRect.minX / snapshot.scaleX, y: pixelRect.minY / snapshot.scaleY,
                          width: pixelRect.width / snapshot.scaleX, height: pixelRect.height / snapshot.scaleY)
        let clip = CGPath(roundedRect: rect, cornerWidth: min(snapshot.radius, rect.width / 2),
                          cornerHeight: min(snapshot.radius, rect.height / 2), transform: nil)
        if snapshot.shadow {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: NSColor.black.withAlphaComponent(0.5).cgColor)
            context.addPath(clip)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            context.restoreGState()
            context.saveGState()
            context.addPath(clip)
            context.clip()
            context.clear(rect)
            context.restoreGState()
        }
        context.addPath(clip)
        context.clip()
        context.draw(snapshot.image, in: snapshot.frame)
        paintMarks(snapshot, context: context)
        guard let image = context.makeImage() else { throw ScreenCaptureError.cannotEncode }
        return image
    }

    static func paintMarks(_ snapshot: CaptureRender, context: CGContext) {
        context.saveGState()
        context.clip(to: snapshot.selection)
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer {
            NSGraphicsContext.current = old
            context.restoreGState()
        }

        for mark in snapshot.marks {
            guard let start = mark.points.first, let end = mark.points.last else { continue }
            context.saveGState()
            context.setStrokeColor(mark.color.cgColor)
            context.setFillColor(mark.color.cgColor)
            context.setLineWidth(mark.width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            switch mark.tool {
            case .rectangle: context.stroke(mark.box)
            case .ellipse: context.strokeEllipse(in: mark.box)
            case .line, .arrow, .pen:
                context.beginPath()
                context.move(to: start)
                for point in mark.points.dropFirst() { context.addLine(to: point) }
                if mark.tool == .arrow {
                    let angle = atan2(end.y - start.y, end.x - start.x)
                    let length = max(9, mark.width * 3)
                    for side in [-0.54, 0.54] {
                        context.move(to: end)
                        context.addLine(to: CGPoint(x: end.x - length * cos(angle + side),
                                                    y: end.y - length * sin(angle + side)))
                    }
                }
                context.strokePath()
            case .mosaic:
                mosaic(mark.box, cell: max(5, mark.width * 3), snapshot: snapshot, into: context)
            case .highlight:
                context.addRect(snapshot.selection)
                context.addRect(mark.box.intersection(snapshot.selection))
                context.setFillColor(NSColor.black.withAlphaComponent(min(0.86, max(0.15, mark.width / 16))).cgColor)
                context.drawPath(using: .eoFill)
            case .number, .text:
                let font = NSFont.systemFont(ofSize: max(13, mark.width * 3.5), weight: .semibold)
                if mark.tool == .number { context.fillEllipse(in: mark.box) }
                let foreground: NSColor = mark.tool == .number ? .white : mark.color
                (mark.text as NSString).draw(at: CGPoint(x: start.x + (mark.tool == .number ? 7 : 0),
                                                        y: start.y + (mark.tool == .number ? 3 : 0)),
                                             withAttributes: [.font: font, .foregroundColor: foreground])
            case .select: break
            }
            context.restoreGState()
        }
    }

    private static func mosaic(_ area: CGRect, cell: CGFloat, snapshot: CaptureRender, into context: CGContext) {
        let area = area.intersection(snapshot.frame)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
        let crop = CGRect(x: (area.minX - snapshot.frame.minX) * snapshot.scaleX,
                          y: (snapshot.frame.maxY - area.maxY) * snapshot.scaleY,
                          width: area.width * snapshot.scaleX, height: area.height * snapshot.scaleY).integral
        guard let image = snapshot.image.cropping(to: crop),
              let small = bitmap(width: max(1, Int(ceil(area.width / cell))),
                                 height: max(1, Int(ceil(area.height / cell)))) else { return }
        small.interpolationQuality = .medium
        small.draw(image, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        if let blurred = small.makeImage() {
            context.interpolationQuality = .none
            context.draw(blurred, in: area)
        }
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

enum CaptureOutput {
    static func data(for image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ScreenCaptureError.cannotEncode
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenCaptureError.cannotEncode }
        return data as Data
    }

    static func writeImage(_ image: CGImage, to url: URL) throws {
        try data(for: image).write(to: url, options: .atomic)
    }

    @MainActor
    static func copyImage(_ image: CGImage, on pasteboard: NSPasteboard = .general) throws {
        let png = try data(for: image)
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { throw ScreenCaptureError.pasteboard }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw ScreenCaptureError.pasteboard }
    }
}
