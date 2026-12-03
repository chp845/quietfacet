import CoreGraphics
import Foundation
import Vision

enum TextRecognizing {
    static func recognize(_ image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        let languages = request.supportedRecognitionLanguages
        let preference = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        let selected = preference.filter { languages.contains($0) }
        if !selected.isEmpty { request.recognitionLanguages = selected }
        let observations = try await request.perform(on: image)
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
