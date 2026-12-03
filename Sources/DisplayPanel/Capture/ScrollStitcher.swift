import CoreGraphics

enum ScrollStitchError: Error {
    case invalidViewport, renderingFailed
}

enum ScrollAppendResult: Equatable {
    case unchanged, appended, needsOverlap, reachedLimit
}

actor ScrollStitcher {
    private static let maximumHeight = 16_000
    private static let maximumPixels = 25_000_000

    private let width: Int
    private var strips: [CGImage]
    private var previous: Scanlines
    private var result: CGImage?
    private(set) var height: Int

    init(first: CGImage) throws {
        guard first.width >= 32, first.height >= 48, Self.fits(width: first.width, height: first.height) else {
            throw ScrollStitchError.invalidViewport
        }
        width = first.width
        height = first.height
        strips = [try Self.bitmapCopy(first)]
        previous = try Scanlines(first)
    }

    func append(_ image: CGImage) throws -> ScrollAppendResult {
        guard result == nil else { return .reachedLimit }
        guard image.width == width, image.height == previous.height else { return .needsOverlap }
        let next = try Scanlines(image)
        switch previous.alignment(with: next) {
        case .unchanged: return .unchanged
        case .unmatched: return .needsOverlap
        case let .downward(rows):
            guard Self.fits(width: width, height: height + rows) else { return .reachedLimit }
            guard let bottom = image.cropping(to: CGRect(x: 0, y: image.height - rows, width: width, height: rows))
            else { throw ScrollStitchError.renderingFailed }
            // A cropped image can retain the full input buffer. Keep only the new rows.
            strips.append(try Self.bitmapCopy(bottom))
            height += rows
            previous = next
            return .appended
        }
    }

    func finish() throws -> CGImage {
        if let result { return result }
        if strips.count == 1, let image = strips.popLast() {
            result = image
            return image
        }
        guard let context = Self.bitmap(width: width, height: height) else { throw ScrollStitchError.renderingFailed }
        var bottom = 0
        while let strip = strips.popLast() {
            context.draw(strip, in: CGRect(x: 0, y: bottom, width: width, height: strip.height))
            bottom += strip.height
        }
        guard let image = context.makeImage() else { throw ScrollStitchError.renderingFailed }
        result = image
        return image
    }

    private static func fits(width: Int, height: Int) -> Bool {
        width > 0 && height <= maximumHeight && height <= maximumPixels / width
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func bitmapCopy(_ image: CGImage) throws -> CGImage {
        guard let context = bitmap(width: image.width, height: image.height) else { throw ScrollStitchError.renderingFailed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw ScrollStitchError.renderingFailed }
        return result
    }

    private struct Scanlines {
        enum Alignment { case unchanged, unmatched, downward(Int) }

        private static let columns = 20
        private static let rowBytes = columns * 4
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) throws {
            height = image.height
            guard let context = ScrollStitcher.bitmap(width: Self.columns, height: height),
                  let storage = context.data else { throw ScrollStitchError.renderingFailed }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: height))
            var rows: [UInt8] = []
            rows.reserveCapacity(height * Self.rowBytes)
            for row in 0..<height {
                let start = storage.advanced(by: row * context.bytesPerRow).assumingMemoryBound(to: UInt8.self)
                rows.append(contentsOf: UnsafeBufferPointer(start: start, count: Self.rowBytes))
            }
            bytes = rows
        }

        func alignment(with next: Self) -> Alignment {
            if bytes == next.bytes || score(shift: 0, next: next) < 0.40 { return .unchanged }
            let maximumShift = height - max(16, height / 8)
            let candidates = (-maximumShift...maximumShift).filter { abs($0) >= 3 }
                .map { (shift: $0, score: score(shift: $0, next: next, cutoff: 5.70)) }
            guard let best = candidates.min(by: { $0.score < $1.score }), best.score < 5 else { return .unmatched }
            if best.shift < 0 { return .unmatched }
            guard let alternative = candidates.filter({ abs($0.shift - best.shift) > 2 }).map(\.score).min(),
                  alternative - best.score >= 0.70 else { return .unmatched }
            return .downward(best.shift)
        }

        private func score(shift: Int, next: Self, cutoff: Double = .infinity) -> Double {
            let overlap = height - abs(shift)
            let margin = min(8, overlap / 8)
            let rows = min(28, overlap - margin * 2)
            let start = max(0, shift)
            let nextStart = max(0, -shift)
            let sampleCount = rows * (Self.columns - 2) * 3
            let maximumDifference = cutoff * Double(sampleCount)
            var difference = 0
            for index in 0..<rows {
                let row = margin + index * (overlap - margin * 2) / rows
                let a = (start + row) * Self.rowBytes
                let b = (nextStart + row) * Self.rowBytes
                // Ignore side edges where scrollbars and window borders often remain fixed.
                for column in 1..<(Self.columns - 1) {
                    let p = column * 4
                    difference += abs(Int(bytes[a + p]) - Int(next.bytes[b + p]))
                    difference += abs(Int(bytes[a + p + 1]) - Int(next.bytes[b + p + 1]))
                    difference += abs(Int(bytes[a + p + 2]) - Int(next.bytes[b + p + 2]))
                }
                if Double(difference) > maximumDifference { return .infinity }
            }
            return Double(difference) / Double(sampleCount)
        }
    }
}
