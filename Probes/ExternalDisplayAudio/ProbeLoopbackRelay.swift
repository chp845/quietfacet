import CoreAudio
import Foundation
import Synchronization

private func selectStream(_ device: AudioObjectID, proc: AudioDeviceIOProcID, input: Bool, enabled: Bool) throws {
    var usage = AudioHardwareIOProcStreamUsage(mIOProc: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self),
                                               mNumberStreams: 1, mStreamIsOn: enabled ? 1 : 0)
    var property = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyIOProcStreamUsage,
        mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    try checkAudio(AudioObjectSetPropertyData(device, &property, 0, nil,
                                         UInt32(MemoryLayout<AudioHardwareIOProcStreamUsage>.size), &usage),
              "Selecting relay streams")
}

final class ProbeLoopbackRelay: @unchecked Sendable {
    private let fifo = StereoFIFO(capacity: 4096)
    private let peak = Atomic<Float>(0)
    public let display: AudioObjectID
    public let loopback: AudioObjectID
    private var inputProc: AudioDeviceIOProcID?
    private var outputProc: AudioDeviceIOProcID?

    public static func supports(_ display: AudioHardwareDevice) -> Bool {
        (try? validate(display)) != nil
    }

    private static func validate(_ display: AudioHardwareDevice) throws {
        let streams = try display.streams
        guard streams.count == 1,
              let format = try streams.first?.virtualFormat,
              format.mSampleRate == 48_000, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              format.mBytesPerFrame == 8, format.mChannelsPerFrame == 2 else {
            throw DisplayAudioError.unsupportedFormat
        }
    }

    public init(loopback: AudioHardwareDevice, display: AudioHardwareDevice) throws {
        self.loopback = loopback.id
        self.display = display.id
        try Self.validate(display)
        do {
            try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&inputProc, loopback.id, nil) { [weak self] _, input, _, _, _ in
                guard let self, input.pointee.mNumberBuffers == 1 else { return }
                let buffer = input.pointee.mBuffers
                guard buffer.mNumberChannels == 2, let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                self.fifo.push(samples, frames: Int(buffer.mDataByteSize) / 8)
            }, "Creating the loopback reader")
            try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&outputProc, display.id, nil) { [weak self] _, _, _, output, _ in
                guard let self, output.pointee.mNumberBuffers == 1 else { return }
                let buffer = output.pointee.mBuffers
                guard buffer.mNumberChannels == 2, let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let frames = Int(buffer.mDataByteSize) / 8
                self.fifo.pop(samples, frames: frames)
                var maximum: Float = 0
                for index in 0..<(frames * 2) { maximum = max(maximum, abs(samples[index])) }
                if maximum > self.peak.load(ordering: .relaxed) {
                    self.peak.store(maximum, ordering: .relaxed)
                }
            }, "Creating the DisplayPort writer")
            guard let inputProc, let outputProc else { throw DisplayAudioError.missingIO }
            try selectStream(loopback.id, proc: inputProc, input: false, enabled: false)
            try checkAudio(AudioDeviceStart(loopback.id, inputProc), "Starting the loopback reader")
            try checkAudio(AudioDeviceStart(display.id, outputProc), "Starting the DisplayPort writer")
        } catch {
            stop()
            throw error
        }
    }

    public func samplePeak() -> Float { peak.exchange(0, ordering: .relaxed) }

    public func stop() {
        if let inputProc {
            AudioDeviceStop(loopback, inputProc)
            AudioDeviceDestroyIOProcID(loopback, inputProc)
            self.inputProc = nil
        }
        if let outputProc {
            AudioDeviceStop(display, outputProc)
            AudioDeviceDestroyIOProcID(display, outputProc)
            self.outputProc = nil
        }
    }

    deinit { stop() }
}
