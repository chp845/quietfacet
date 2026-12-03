import DisplayControl
import Testing

private func brightnessReply(maximum: UInt16, value: UInt16) -> [UInt8] {
    let data: [UInt8] = [
        0x6e, 0x88, 0x02, 0, 0x10, 0, UInt8(maximum >> 8), UInt8(truncatingIfNeeded: maximum),
        UInt8(value >> 8), UInt8(truncatingIfNeeded: value),
    ]
    return data + [data.reduce(UInt8(0x50), ^)]
}

@Test func backlightReplyPreservesTheReportedScale() throws {
    let level = try #require(BacklightLevel(reply: brightnessReply(maximum: 1000, value: 380)))
    #expect(level.value == 380)
    #expect(level.maximum == 1000)
    #expect(level.value(at: level.fraction + 0.0625) == 443)
    #expect(level.value(at: -0.2) == 0)
    #expect(level.value(at: 1.2) == 1000)
}

@Test func backlightRejectsCorruptAndInvalidDeviceReplies() {
    var corrupt = brightnessReply(maximum: 100, value: 38)
    corrupt[10] ^= 1
    #expect(BacklightLevel(reply: corrupt) == nil)
    #expect(BacklightLevel(reply: [0x6e, 0x88, 0x02, 0, 0x10]) == nil)
    #expect(BacklightLevel(reply: brightnessReply(maximum: 0, value: 0)) == nil)
    #expect(BacklightLevel(reply: brightnessReply(maximum: 100, value: 120)) == nil)
}

@Test func videoControlDoesNotConfuseBrightnessAndVolumeReplies() throws {
    var data = Array(brightnessReply(maximum: 100, value: 36).prefix(10))
    data[4] = 0x62
    let reply = data + [data.reduce(UInt8(0x50), ^)]
    #expect(BacklightLevel(reply: reply) == nil)
    let level = try #require(BacklightLevel(reply: reply, code: 0x62))
    #expect(level.fraction == 0.36)
    #expect(level.value(at: .infinity) == 36)
}
