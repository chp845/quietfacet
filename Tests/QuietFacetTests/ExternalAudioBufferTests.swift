import XPC
import Testing
@testable import AudioTransport

@Test func displayAudioFollowsTheSystemOutputThenTheRememberedDevice() {
    let candidates = ["DP:first", "HDMI:second"]
    #expect(ExternalAudioConfiguration.targetUID(candidates: candidates, systemOutput: "HDMI:second", saved: "DP:first") == "HDMI:second")
    #expect(ExternalAudioConfiguration.targetUID(candidates: candidates, systemOutput: ExternalAudioConfiguration.deviceUID, saved: "DP:first") == "DP:first")
    #expect(ExternalAudioConfiguration.targetUID(candidates: candidates, systemOutput: "speakers", saved: "unplugged") == nil)
}

@Test func displayAudioCanReplaceAnUnpluggedDisplayOrWaitForOne() {
    #expect(ExternalAudioConfiguration.targetUID(candidates: ["HDMI:new"], systemOutput: "speakers", saved: "DP:old") == "HDMI:new")
    #expect(ExternalAudioConfiguration.targetUID(candidates: [], systemOutput: "speakers", saved: "DP:old") == nil)
}

@Test func displayAudioBufferSharesStereoSamplesBetweenMappings() throws {
    let reader = try SharedDisplayAudioBuffer.create()
    let writer = try SharedDisplayAudioBuffer.attach(reader.makeHandle())

    let source: [Float] = [0.5, -0.5, 1, -1]
    source.withUnsafeBufferPointer {
        writer.push($0.baseAddress!, frames: 2, gain: 0.5)
    }
    var samples = [Float](repeating: 1, count: 6)
    samples.withUnsafeMutableBufferPointer {
        reader.pop($0.baseAddress!, frames: 3)
    }
    #expect(samples == [0.25, -0.25, 0.5, -0.5, 0, 0])
}

@Test func displayAudioBufferExpectsAnXPCSharedMemoryHandle() {
    #expect(throws: DisplayAudioError.self) {
        _ = try SharedDisplayAudioBuffer.attach(xpc_dictionary_create_empty())
    }
}
