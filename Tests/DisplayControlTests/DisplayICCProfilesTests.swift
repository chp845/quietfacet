import DisplayControl
import Foundation
import Testing

@Test func validatesAppleRGBDisplayProfilesUsingFileByteOrder() {
    let directory = URL(filePath: "/System/Library/ColorSync/Profiles", directoryHint: .isDirectory)
    #expect(DisplayICCProfiles.isUsableProfile(directory.appending(path: "Display P3.icc")))
    #expect(DisplayICCProfiles.isUsableProfile(directory.appending(path: "sRGB Profile.icc")))
}

@Test func recognizesOnlyQuietFacetGeneratedDisplayProfiles() {
    let system = URL(filePath: "/Library/ColorSync/Profiles/Displays", directoryHint: .isDirectory)
    let user = URL(filePath: "/Users/example/Library/ColorSync/Profiles", directoryHint: .isDirectory)
    let id = "79DE36F2-17BA-4E97-A956-B8D6B157A17B"
    let virtualName = "QuietFacet HiDPI-\(id).icc"

    #expect(DisplayICCProfiles.isVirtualDisplayProfile(system.appending(path: virtualName)))
    #expect(DisplayICCProfiles.isVirtualDisplayProfile(
        system.appending(path: "QuietFacet Temporary HiDPI Validation-\(id).icc")
    ))
    #expect(!DisplayICCProfiles.isVirtualDisplayProfile(user.appending(path: virtualName)))
    #expect(!DisplayICCProfiles.isVirtualDisplayProfile(system.appending(path: "DELL P2419H-\(id).icc")))
    #expect(!DisplayICCProfiles.isVirtualDisplayProfile(system.appending(path: "QuietFacet HiDPI-calibration.icc")))
}

@Test func cleanupProtectsOnlineUUIDAndProfilesStillRegisteredToOtherDevices() throws {
    let directory = URL(filePath: "/Library/ColorSync/Profiles/Displays", directoryHint: .isDirectory)
    let id = UUID()
    let generated = directory.appending(path: "QuietFacet HiDPI-\(id).icc")
    #expect(DisplayICCProfiles.isRetiredVirtualProfile(generated, onlineUUIDs: [], registered: []))
    #expect(!DisplayICCProfiles.isRetiredVirtualProfile(generated, onlineUUIDs: [id], registered: []))
    #expect(!DisplayICCProfiles.isRetiredVirtualProfile(generated, onlineUUIDs: [], registered: [generated.resolvingSymlinksInPath()]))
    let physical = directory.appending(path: "DELL P2419H-\(id).icc")
    #expect(!DisplayICCProfiles.isRetiredVirtualProfile(physical, onlineUUIDs: [], registered: []))
}
