import CoreAudio
import Foundation

public enum DisplayAudioError: LocalizedError {
    case unsupportedFormat
    case missingIO
    case coreAudio(String, OSStatus)
    case sharedBuffer(String, Int32)
    case channel(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "The display requires interleaved stereo Float32 at 48 kHz."
        case .missingIO: "Core Audio did not return the required I/O callbacks."
        case .coreAudio(let operation, let status): "\(operation) (\(status))"
        case .channel(let message): message
        case .sharedBuffer(let operation, let code): "\(operation): \(String(cString: strerror(code)))"
        }
    }
}

public func checkAudio(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw DisplayAudioError.coreAudio(operation, status) }
}
