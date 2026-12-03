import Foundation

package enum DisplayFeature: String, CaseIterable, Codable, Sendable {
    case dithering = "enableDither"
    case uniformity = "uniformity2D"
}

package enum DisplayConnection: String, Codable, Sendable {
    case builtIn
    case external
}

package struct DisplayProfile: Hashable, Codable, Sendable {
    package let macModel: String
    package let macOSBuild: String
    package let connection: DisplayConnection
    package let vendor: UInt32
    package let product: UInt32
    package let driver: String
    package let port: UInt32?
    package let transport: String?

    package init(
        macModel: String, macOSBuild: String, connection: DisplayConnection,
        vendor: UInt32, product: UInt32, driver: String, port: UInt32?, transport: String?
    ) {
        self.macModel = macModel
        self.macOSBuild = macOSBuild
        self.connection = connection
        self.vendor = vendor
        self.product = product
        self.driver = driver
        self.port = port
        self.transport = transport
    }
}

package struct DisplayIdentity: Hashable, Codable, Sendable {
    package let profile: DisplayProfile
    package let serial: UInt32

    package init(profile: DisplayProfile, serial: UInt32) {
        self.profile = profile
        self.serial = serial
    }
}

package struct DriverDisplay: Sendable {
    package let id: DisplayIdentity
    package let displayID: UInt32?
    package let registryID: UInt64
    package let name: String
    package let properties: [DisplayFeature: Bool]

    package init(id: DisplayIdentity, displayID: UInt32? = nil, registryID: UInt64, name: String,
                 properties: [DisplayFeature: Bool]) {
        self.id = id
        self.displayID = displayID
        self.registryID = registryID
        self.name = name
        self.properties = properties
    }

    package func value(for feature: DisplayFeature) -> Bool? {
        if feature == .uniformity && id.profile.connection != .builtIn {
            return nil
        }
        return properties[feature]
    }
}

package struct DisplaySupport: Hashable, Codable, Sendable {
    package let profile: DisplayProfile
    package let feature: DisplayFeature

    package init(profile: DisplayProfile, feature: DisplayFeature) {
        self.profile = profile
        self.feature = feature
    }

    package static func bundled() throws -> Set<Self> {
        guard let url = Bundle.main.url(forResource: "DisplaySupport", withExtension: "json")
            ?? Bundle.module.url(forResource: "DisplaySupport", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        var support = Set(try decoder.decode([Self].self, from: Data(contentsOf: url)))
        if let local = Bundle.main.object(forInfoDictionaryKey: "LocalDisplaySupport") {
            let data = try JSONSerialization.data(withJSONObject: local)
            support.formUnion(try decoder.decode([Self].self, from: data))
        }
        return support
    }
}

package enum DisplayDriverError: Error, Equatable {
    case changedDevice
    case cannotRead
    case writeRejected(Int32)
    case readbackMismatch
}

package protocol DisplayDriver: Sendable {
    func connectedDisplays() -> [DriverDisplay]
    func write(
        _ value: Bool, feature: DisplayFeature, to display: DriverDisplay, expecting previous: Bool
    ) throws
}

package struct DisplayChange: Hashable, Codable, Sendable {
    package let display: DisplayIdentity
    package let feature: DisplayFeature

    package init(display: DisplayIdentity, feature: DisplayFeature) {
        self.display = display
        self.feature = feature
    }
}

package struct DisplayRecovery: Codable, Sendable {
    package let change: DisplayChange
    package let original: Bool
    var reapply: Bool?
}

package struct RecoveryJournal: Sendable {
    let url: URL

    package init(url: URL) {
        self.url = url
    }

    package func load() throws -> [DisplayChange: Bool] {
        try loadRecords().mapValues(\.original)
    }

    fileprivate func loadRecords() throws -> [DisplayChange: DisplayRecovery] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }

        var entries: [DisplayChange: DisplayRecovery] = [:]
        for entry in try JSONDecoder().decode([DisplayRecovery].self, from: data) {
            guard entries.updateValue(entry, forKey: entry.change) == nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return entries
    }

    package func save(_ entries: [DisplayChange: Bool]) throws {
        try saveRecords(entries.map { DisplayRecovery(change: $0.key, original: $0.value) })
    }

    fileprivate func saveRecords(_ entries: [DisplayRecovery]) throws {
        let data = try JSONEncoder().encode(entries)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

package enum DisplayUnavailableReason: Sendable, Equatable {
    case builtInOnly
    case propertyUnavailable
    case unverifiedConfiguration
}

package enum DisplayState: Sendable, Equatable {
    case unsupported(DisplayUnavailableReason)
    case observed(driverEnabled: Bool, managed: Bool)
    case failed(driverEnabled: Bool?)
}

package struct DisplayStatus: Sendable {
    package let identity: DisplayIdentity
    package let canRestore: Bool
    package let displayID: UInt32?
    package let name: String
    package let connection: DisplayConnection
    package let states: [DisplayFeature: DisplayState]
}

package struct DisplaySnapshot: Sendable {
    package let displays: [DisplayStatus]
    package let canRestore: Bool
    package let unavailableRecovery: Bool
}

package actor DisplayController {
    private let driver: any DisplayDriver
    private let support: Set<DisplaySupport>
    private let journal: RecoveryJournal
    private var records: [DisplayChange: DisplayRecovery]
    private var failures: Set<DisplayChange> = []

    package init(driver: any DisplayDriver, support: Set<DisplaySupport>, journal: RecoveryJournal) throws {
        self.driver = driver
        self.support = support
        self.journal = journal
        records = try journal.loadRecords()
    }

    package func snapshot() -> DisplaySnapshot {
        makeSnapshot(from: driver.connectedDisplays())
    }

    package func set(_ feature: DisplayFeature, enabled: Bool, on identity: DisplayIdentity) -> DisplaySnapshot {
        let displays = driver.connectedDisplays()
        guard let display = displays.first(where: { $0.id == identity }),
              isSupported(display, feature: feature), let current = display.value(for: feature) else {
            return makeSnapshot(from: displays)
        }
        if enabled {
            applyDisable(feature, to: display, current: current)
        } else {
            restoreChanges(for: feature, on: identity, from: displays)
        }
        return snapshot()
    }

    package func restore(on identity: DisplayIdentity? = nil) -> DisplaySnapshot {
        restoreChanges(for: nil, on: identity, from: driver.connectedDisplays())
        return snapshot()
    }

    package func reapply() -> DisplaySnapshot {
        for display in driver.connectedDisplays() {
            for feature in DisplayFeature.allCases {
                let change = DisplayChange(display: display.id, feature: feature)
                guard let record = records[change], isSupported(display, feature: feature),
                      let current = display.value(for: feature) else { continue }
                // Older journals only saved the original. Adopt a legacy choice when the
                // driver still confirms that the original enabled value was turned off.
                if record.reapply == true || (record.reapply == nil && record.original && !current) {
                    applyDisable(feature, to: display, current: current)
                } else if record.reapply == nil {
                    do {
                        try store(DisplayRecovery(change: change, original: record.original, reapply: false), for: change)
                    } catch {
                        failures.insert(change)
                    }
                }
            }
        }
        return snapshot()
    }

    private func isSupported(_ display: DriverDisplay, feature: DisplayFeature) -> Bool {
        support.contains(DisplaySupport(profile: display.id.profile, feature: feature))
    }

    private func applyDisable(_ feature: DisplayFeature, to display: DriverDisplay, current: Bool) {
        let change = DisplayChange(display: display.id, feature: feature)
        do {
            let original = records[change]?.original ?? current
            if records[change] == nil {
                try store(DisplayRecovery(change: change, original: original, reapply: false), for: change)
            }
            if current {
                try driver.write(false, feature: feature, to: display, expecting: current)
            }
            if records[change]?.reapply != true {
                try store(DisplayRecovery(change: change, original: original, reapply: true), for: change)
            }
            failures.remove(change)
        } catch {
            failures.insert(change)
        }
    }

    private func store(_ record: DisplayRecovery?, for change: DisplayChange) throws {
        var updated = records
        updated[change] = record
        try journal.saveRecords(Array(updated.values))
        records = updated
    }

    private func restoreChanges(for feature: DisplayFeature?, on identity: DisplayIdentity?, from displays: [DriverDisplay]) {
        for (change, var record) in records {
            guard identity == nil || change.display == identity, feature == nil || change.feature == feature else { continue }
            do {
                if record.reapply != false {
                    record.reapply = false
                    try store(record, for: change)
                }
                guard let display = displays.first(where: { $0.id == change.display }),
                      isSupported(display, feature: change.feature),
                      let current = display.value(for: change.feature) else { continue }
                if current != record.original {
                    try driver.write(record.original, feature: change.feature, to: display, expecting: current)
                }
                try store(nil, for: change)
                failures.remove(change)
            } catch {
                failures.insert(change)
            }
        }
    }

    private func makeSnapshot(from displays: [DriverDisplay]) -> DisplaySnapshot {
        var restorable: Set<DisplayChange> = []
        let statuses = displays.map { display in
            var states: [DisplayFeature: DisplayState] = [:]
            let connection = display.id.profile.connection
            for feature in DisplayFeature.allCases {
                let change = DisplayChange(display: display.id, feature: feature)
                let value = display.value(for: feature)
                let verified = isSupported(display, feature: feature)
                if verified, value != nil, records[change] != nil {
                    restorable.insert(change)
                }
                if failures.contains(change) {
                    states[feature] = .failed(driverEnabled: value)
                } else if feature == .uniformity, connection == .external {
                    states[feature] = .unsupported(.builtInOnly)
                } else if let value, verified {
                    states[feature] = .observed(driverEnabled: value, managed: records[change]?.reapply == true)
                } else {
                    states[feature] = .unsupported(value == nil ? .propertyUnavailable : .unverifiedConfiguration)
                }
            }
            return DisplayStatus(identity: display.id, canRestore: restorable.contains { $0.display == display.id },
                                 displayID: display.displayID, name: display.name, connection: connection, states: states)
        }
        return DisplaySnapshot(
            displays: statuses,
            canRestore: !restorable.isEmpty,
            unavailableRecovery: records.keys.contains(where: { !restorable.contains($0) })
        )
    }
}
