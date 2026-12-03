import DisplayControl
import Foundation

let driver = IORegistryDisplayDriver()
let arguments = Array(CommandLine.arguments.dropFirst())

struct PropertyReport: Encodable {
    let property: DisplayFeature
    let value: Bool?
}

struct DeviceReport: Encodable {
    let name: String
    let registryID: String
    let profile: DisplayProfile
    let properties: [PropertyReport]
}

struct VerificationReport: Encodable {
    let display: String
    let property: DisplayFeature
    let original: Bool
    let temporaryReadback: Bool
    let restoredReadback: Bool
    let supportCandidate: DisplaySupport
}

enum ProbeError: LocalizedError {
    case usage
    case unsupported
    case recoveryPending
    case recoveryUnavailable

    var errorDescription: String? {
        switch self {
        case .usage: "Usage: QuietFacetDisplayProbe list | verify <registry ID> <enableDither|uniformity2D> | restore"
        case .unsupported: "The requested property is unavailable on this identified display."
        case .recoveryPending: "A probe recovery is pending. Run restore before starting a new verification."
        case .recoveryUnavailable: "The original display or property is unavailable. The recovery record was retained."
        }
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
}

func restore(_ original: Bool, change: DisplayChange, driver: IORegistryDisplayDriver) throws {
    guard let display = driver.connectedDisplays().first(where: { $0.id == change.display }),
          let current = display.value(for: change.feature) else {
        throw ProbeError.recoveryUnavailable
    }
    if current != original {
        try driver.write(original, feature: change.feature, to: display, expecting: current)
    }
}

func verify(_ id: UInt64, feature: DisplayFeature, driver: IORegistryDisplayDriver) throws {
    let lock = try DisplayWriteLock(directory: DisplayStorage.directory)
    defer { withExtendedLifetime(lock) {} }
    let journal = probeJournal()
    guard try journal.load().isEmpty else { throw ProbeError.recoveryPending }
    guard let display = driver.connectedDisplays().first(where: { $0.registryID == id }),
          let original = display.value(for: feature) else {
        throw ProbeError.unsupported
    }

    let change = DisplayChange(display: display.id, feature: feature)
    try journal.save([change: original])
    let trial = Result { try driver.write(!original, feature: feature, to: display, expecting: original) }
    try restore(original, change: change, driver: driver)
    try journal.save([:])
    try trial.get()
    try printJSON(VerificationReport(
        display: display.name, property: feature, original: original, temporaryReadback: !original,
        restoredReadback: original, supportCandidate: DisplaySupport(profile: display.id.profile, feature: feature)
    ))
}

func probeJournal() -> RecoveryJournal {
    RecoveryJournal(url: DisplayStorage.directory.appending(path: "DisplayProbeRecovery.json"))
}

do {
    switch arguments.first {
    case nil, "list":
        guard arguments.count <= 1 else { throw ProbeError.usage }
        let reports = driver.connectedDisplays().map { display in
            DeviceReport(
                name: display.name, registryID: String(display.registryID), profile: display.id.profile,
                properties: DisplayFeature.allCases.map {
                    PropertyReport(property: $0, value: display.value(for: $0))
                }
            )
        }
        try printJSON(reports)
    case "verify" where arguments.count == 3:
        guard let id = UInt64(arguments[1]), let feature = DisplayFeature(rawValue: arguments[2]) else {
            throw ProbeError.usage
        }
        try verify(id, feature: feature, driver: driver)
    case "restore" where arguments.count == 1:
        let lock = try DisplayWriteLock(directory: DisplayStorage.directory)
        defer { withExtendedLifetime(lock) {} }
        let journal = probeJournal()
        let entries = try journal.load()
        for (change, value) in entries {
            try restore(value, change: change, driver: driver)
        }
        try journal.save([:])
    default:
        throw ProbeError.usage
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
