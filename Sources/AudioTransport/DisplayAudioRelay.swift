import CoreAudio
import Foundation
import Synchronization

public final class DisplayAudioRelay: @unchecked Sendable {
    private let buffer: SharedDisplayAudioBuffer
    private let peak = Atomic<Float>(0)
    public let display: AudioObjectID
    private var outputProc: AudioDeviceIOProcID?

    public static func supports(_ display: AudioHardwareDevice) -> Bool {
        (try? validate(display)) != nil
    }

    private static func validate(_ display: AudioHardwareDevice) throws {
        let streams = try display.streams
        guard try !display.outputStreamConfiguration.isEmpty, streams.count == 1,
              let format = try streams.first?.virtualFormat,
              format.mSampleRate == 48_000, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              format.mBytesPerFrame == 8, format.mChannelsPerFrame == 2 else {
            throw DisplayAudioError.unsupportedFormat
        }
    }

    public init(display: AudioHardwareDevice, buffer: SharedDisplayAudioBuffer, measurePeak: Bool) throws {
        self.display = display.id
        self.buffer = buffer
        try Self.validate(display)
        do {
            try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&outputProc, display.id, nil) { [weak self] _, _, _, output, _ in
                guard let self, output.pointee.mNumberBuffers == 1 else { return }
                let outputBuffer = output.pointee.mBuffers
                guard outputBuffer.mNumberChannels == 2,
                      let samples = outputBuffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let frames = Int(outputBuffer.mDataByteSize) / 8
                self.buffer.pop(samples, frames: frames)
                if measurePeak {
                    var maximum: Float = 0
                    for index in 0..<(frames * 2) { maximum = max(maximum, abs(samples[index])) }
                    if maximum > self.peak.load(ordering: .relaxed) {
                        self.peak.store(maximum, ordering: .relaxed)
                    }
                }
            }, "Creating the display audio writer")
            guard let outputProc else { throw DisplayAudioError.missingIO }
            try checkAudio(AudioDeviceStart(display.id, outputProc), "Starting the display audio writer")
        } catch {
            stop()
            throw error
        }
    }

    public func samplePeak() -> Float { peak.exchange(0, ordering: .relaxed) }

    public func stop() {
        guard let outputProc else { return }
        AudioDeviceStop(display, outputProc)
        AudioDeviceDestroyIOProcID(display, outputProc)
        self.outputProc = nil
    }

    deinit { stop() }
}
