import DisplayControl
import Foundation
import Testing

private struct Fixture {
    let driver: FakeDriver
    let journal: RecoveryJournal
    let directory: URL
    let builtIn: DriverDisplay
    let external: DriverDisplay

    init() {
        builtIn = Self.display(connection: .builtIn, registryID: 11)
        external = Self.display(connection: .external, registryID: 12)
        driver = FakeDriver([builtIn, external])
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        journal = RecoveryJournal(url: directory.appending(path: "recovery.json"))
    }

    private static func display(connection: DisplayConnection, registryID: UInt64) -> DriverDisplay {
        let profile = DisplayProfile(
            macModel: "TestMac", macOSBuild: "TestBuild", connection: connection,
            vendor: 1, product: UInt32(registryID), driver: "TestFramebuffer", port: nil, transport: nil
        )
        return DriverDisplay(
            id: DisplayIdentity(profile: profile, serial: UInt32(registryID)),
            registryID: registryID, name: connection.rawValue, properties: [.dithering: true, .uniformity: true]
        )
    }

    func controller(support: Set<DisplaySupport>) throws -> DisplayController {
        try DisplayController(driver: driver, support: support, journal: journal)
    }

    func removeJournal() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class FakeDriver: DisplayDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [DriverDisplay]
    private var writes: [DisplayChange] = []
    private var rejectReadback = false

    init(_ displays: [DriverDisplay]) { self.displays = displays }

    func connectedDisplays() -> [DriverDisplay] { lock.withLock { displays } }

    func history() -> [DisplayChange] { lock.withLock { writes } }

    func setDisplays(_ newDisplays: [DriverDisplay]) {
        lock.withLock { displays = newDisplays }
    }

    func rejectNextReadback() {
        lock.withLock { rejectReadback = true }
    }

    func write(
        _ value: Bool, feature: DisplayFeature, to display: DriverDisplay, expecting previous: Bool
    ) throws {
        try lock.withLock {
            guard let index = displays.firstIndex(where: { $0.id == display.id && $0.registryID == display.registryID }),
                  displays[index].value(for: feature) == previous else {
                throw DisplayDriverError.changedDevice
            }
            writes.append(DisplayChange(display: display.id, feature: feature))
            var properties = displays[index].properties
            properties[feature] = value
            displays[index] = DriverDisplay(
                id: display.id, registryID: display.registryID, name: display.name, properties: properties
            )
            if rejectReadback {
                rejectReadback = false
                throw DisplayDriverError.readbackMismatch
            }
        }
    }
}

@Test func unverifiedProfilesAndExternalUniformityDoNotWrite() async throws {
    let fixture = Fixture()
    defer { fixture.removeJournal() }
    let unreadable = DriverDisplay(id: fixture.builtIn.id, registryID: fixture.builtIn.registryID,
                                  name: fixture.builtIn.name, properties: [:])
    fixture.driver.setDisplays([unreadable, fixture.external])
    let controller = try fixture.controller(support: [
        DisplaySupport(profile: fixture.builtIn.id.profile, feature: .dithering),
        DisplaySupport(profile: fixture.external.id.profile, feature: .uniformity),
    ])

    let startup = await controller.snapshot()
    #expect(startup.displays.count == 2)
    #expect(startup.displays.first?.states[.dithering] == .unsupported(.propertyUnavailable))
    #expect(startup.displays.last?.states[.dithering] == .unsupported(.unverifiedConfiguration))
    #expect(startup.displays.last?.states[.uniformity] == .unsupported(.builtInOnly))
    #expect(fixture.driver.history().isEmpty)
    _ = await controller.set(.dithering, enabled: true, on: fixture.builtIn.id)
    _ = await controller.set(.uniformity, enabled: true, on: fixture.external.id)
    #expect(fixture.driver.history().isEmpty)
    #expect(try fixture.journal.load().isEmpty)
}

@Test func independentChangesPersistOriginalAndRestoreOnlyTheSameDevice() async throws {
    let fixture = Fixture()
    defer { fixture.removeJournal() }
    let support: Set<DisplaySupport> = [
        DisplaySupport(profile: fixture.builtIn.id.profile, feature: .uniformity),
        DisplaySupport(profile: fixture.external.id.profile, feature: .dithering),
    ]
    let controller = try fixture.controller(support: support)

    let first = await controller.set(.uniformity, enabled: true, on: fixture.builtIn.id)
    #expect(first.displays.first?.states[.uniformity] == .observed(driverEnabled: false, managed: true))
    let both = await controller.set(.dithering, enabled: true, on: fixture.external.id)
    #expect(both.displays.last?.states[.dithering] == .observed(driverEnabled: false, managed: true))
    #expect(try fixture.journal.load().values.allSatisfy { $0 })
    #expect(try fixture.journal.load().count == 2)

    let changedExternal = try #require(fixture.driver.connectedDisplays().last)
    let replacement = DriverDisplay(
        id: DisplayIdentity(profile: fixture.builtIn.id.profile, serial: 100),
        registryID: 101, name: "Replacement", properties: [.uniformity: false]
    )
    fixture.driver.setDisplays([replacement, changedExternal])
    let restored = await controller.restore()
    #expect(fixture.driver.connectedDisplays().first?.value(for: .uniformity) == false)
    #expect(restored.unavailableRecovery)
    #expect(try fixture.journal.load().count == 1)

    let surviving = try #require(fixture.driver.connectedDisplays().last)
    fixture.driver.setDisplays([fixture.builtIn, surviving])
    let restarted = try fixture.controller(support: support)
    let final = await restarted.restore()
    #expect(!final.unavailableRecovery)
    #expect(!final.canRestore)
    #expect(fixture.driver.history().count == 3)
}

@Test func wakeReappliesOnlyActivePreferenceUntilRestore() async throws {
    let fixture = Fixture()
    defer { fixture.removeJournal() }
    let support: Set<DisplaySupport> = [DisplaySupport(profile: fixture.external.id.profile, feature: .dithering)]
    let controller = try fixture.controller(support: support)

    _ = await controller.set(.dithering, enabled: true, on: fixture.external.id)
    fixture.driver.setDisplays([fixture.external])
    let wake = await controller.reapply()
    #expect(wake.displays.first?.states[.dithering] == .observed(driverEnabled: false, managed: true))
    _ = await controller.set(.dithering, enabled: false, on: fixture.external.id)
    _ = await controller.reapply()
    #expect(fixture.driver.history().count == 3)
    #expect(try fixture.journal.load().isEmpty)
}

@Test func readbackFailureRetainsTheOriginalForRecovery() async throws {
    let fixture = Fixture()
    defer { fixture.removeJournal() }
    let support: Set<DisplaySupport> = [DisplaySupport(profile: fixture.external.id.profile, feature: .dithering)]
    let controller = try fixture.controller(support: support)

    fixture.driver.rejectNextReadback()
    let failed = await controller.set(.dithering, enabled: true, on: fixture.external.id)
    #expect(failed.displays.last?.states[.dithering] == .failed(driverEnabled: false))
    #expect(failed.canRestore)
    #expect(try fixture.journal.load().count == 1)
    let restored = await controller.restore()
    #expect(restored.displays.last?.states[.dithering] == .observed(driverEnabled: true, managed: false))
    #expect(try fixture.journal.load().isEmpty)
}

@Test func supportMatrixOnlyListsBuiltInUniformity() throws {
    let resource = try DisplaySupport.bundled()
    #expect(resource.allSatisfy { $0.feature != .uniformity || $0.profile.connection == .builtIn })
}

@Test func restartRecoversBothChoicesAndOptOutSurvivesAnotherRestart() async throws {
    let fixture = Fixture()
    defer { fixture.removeJournal() }
    let support = Set(DisplayFeature.allCases.map { DisplaySupport(profile: fixture.builtIn.id.profile, feature: $0) })
    let controller = try fixture.controller(support: support)
    for feature in DisplayFeature.allCases {
        _ = await controller.set(feature, enabled: true, on: fixture.builtIn.id)
    }
    fixture.driver.setDisplays([fixture.builtIn, fixture.external])
    let restarted = try fixture.controller(support: support)
    let snapshot = await restarted.reapply()
    for feature in DisplayFeature.allCases {
        #expect(snapshot.displays.first?.states[feature] == .observed(driverEnabled: false, managed: true))
    }
    _ = await restarted.set(.uniformity, enabled: false, on: fixture.builtIn.id)
    fixture.driver.setDisplays([fixture.external])
    let reconnect = try fixture.controller(support: support)
    _ = await reconnect.reapply()
    fixture.driver.setDisplays([fixture.external, fixture.builtIn])
    let connected = await reconnect.reapply()
    #expect(connected.displays.last?.states[.uniformity] == .observed(driverEnabled: true, managed: false))
    #expect(connected.displays.last?.states[.dithering] == .observed(driverEnabled: false, managed: true))
    let writes = fixture.driver.history()
    _ = await reconnect.reapply()
    #expect(fixture.driver.history() == writes)
}

@Test func legacyJournalAdoptsOnlyConfirmedDisableAndKeepsTargetsIndependent() async throws {
    let f = Fixture()
    defer { f.removeJournal() }
    let builtIn = DisplayChange(display: f.builtIn.id, feature: .dithering)
    let external = DisplayChange(display: f.external.id, feature: .dithering)
    try f.journal.save([builtIn: true, external: true])
    try f.driver.write(false, feature: .dithering, to: f.builtIn, expecting: true)
    let support = Set([builtIn, external].map { DisplaySupport(profile: $0.display.profile, feature: $0.feature) })
    let controller = try f.controller(support: support)
    let migrated = await controller.reapply()
    #expect(migrated.displays.first?.states[.dithering] == .observed(driverEnabled: false, managed: true))
    #expect(migrated.displays.last?.states[.dithering] == .observed(driverEnabled: true, managed: false))
    _ = await controller.set(.dithering, enabled: true, on: external.display)
    _ = await controller.restore(on: builtIn.display)
    f.driver.setDisplays([f.builtIn, f.external])
    let next = try f.controller(support: support)
    let state = await next.reapply()
    #expect(state.displays.first?.states[.dithering] == .observed(driverEnabled: true, managed: false))
    #expect(state.displays.last?.states[.dithering] == .observed(driverEnabled: false, managed: true))
}
