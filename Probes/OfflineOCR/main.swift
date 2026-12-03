import AppKit
import Vision

struct OCRCheck: Encodable {
    let english: Bool
    let simplifiedChinese: Bool
    let mixed: Bool
    let noText: Bool
    let concealedText: Bool
    let supportedLanguages: [String]
}

@MainActor
func fixture(_ lines: [String], concealed: Bool = false) throws -> CGImage {
    let bounds = CGRect(x: 0, y: 0, width: 820, height: 220)
    guard let bitmap = CGContext(data: nil, width: 820, height: 220, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    bitmap.setFillColor(NSColor.white.cgColor)
    bitmap.fill(bounds)
    let current = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    defer { NSGraphicsContext.current = current }
    for (index, line) in lines.enumerated() {
        (line as NSString).draw(at: CGPoint(x: 20, y: 138 - 67 * index),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black])
    }
    if concealed {
        bitmap.setFillColor(NSColor.black.cgColor)
        bitmap.fill(bounds)
    }
    guard let image = bitmap.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
    return image
}

do {
    let en = try await TextRecognizing.recognize(fixture(["QuietFacet desktop"]))
    let zh = try await TextRecognizing.recognize(fixture(["截图文字识别"]))
    let mix = try await TextRecognizing.recognize(fixture(["QuietFacet desktop", "截图文字识别"]))
    let empty = try await TextRecognizing.recognize(fixture([]))
    let concealed = try await TextRecognizing.recognize(fixture(["QuietFacet desktop", "截图文字识别"], concealed: true))
    let report = OCRCheck(
        english: en.localizedCaseInsensitiveContains("quietfacet"),
        simplifiedChinese: zh.contains("截图") || zh.contains("文字"),
        mixed: mix.localizedCaseInsensitiveContains("quietfacet") && (mix.contains("截图") || mix.contains("文字")),
        noText: empty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        concealedText: concealed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        supportedLanguages: RecognizeTextRequest().supportedRecognitionLanguages.compactMap(\.maximalIdentifier)
    )
    let data = try JSONEncoder().encode(report)
    print(String(decoding: data, as: UTF8.self))
    if !report.english || !report.simplifiedChinese || !report.mixed || !report.noText || !report.concealedText {
        exit(EXIT_FAILURE)
    }
} catch {
    print(error.localizedDescription)
    exit(EXIT_FAILURE)
}
