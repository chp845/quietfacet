@testable import DisplayPanel
import Testing

@Test func brightnessMediaUsagesMatchPhysicalKeyDirections() {
    #expect(BrightnessKeyDirection.dim.usages == [0xC_0000_0070, 0xFF_0000_0005, 0xFF01_0000_0021])
    #expect(BrightnessKeyDirection.brighten.usages == [0xC_0000_006F, 0xFF_0000_0004, 0xFF01_0000_0020])
    #expect(BrightnessKeyDirection.dim.step < 0)
    #expect(BrightnessKeyDirection.brighten.step > 0)
}
