import Foundation

package enum FinderGroupEvent: String, Codable, CaseIterable, Sendable {
    case observation
    case menuAction
}

package struct FinderGroupSnapshot: Codable, Sendable {
    package let runID: UUID
    package let revision: UUID
    package let menuTitle: String

    package init(runID: UUID, menuTitle: String) {
        self.runID = runID
        revision = UUID()
        self.menuTitle = menuTitle
    }
}

package struct FinderGroupReceipt: Codable, Sendable {
    package let runID: UUID
    package let revision: UUID
    package let event: FinderGroupEvent
    package let extensionProcessID: Int32
}

package enum FinderGroupError: LocalizedError {
    case configurationMissing
    case groupUnavailable
    case invalidMessage

    package var errorDescription: String? {
        switch self {
        case .configurationMissing: "Finder group test configuration is missing."
        case .groupUnavailable: "FileManager could not resolve the App Group container."
        case .invalidMessage: "Finder group message failed its run, revision, or event check."
        }
    }
}

package struct FinderGroupConfiguration: Sendable {
    package let identifier: String
    package let runID: UUID

    package init(bundle: Bundle) throws {
        guard let identifier = bundle.object(forInfoDictionaryKey: "FinderProbeGroupIdentifier") as? String,
              let token = bundle.object(forInfoDictionaryKey: "FinderProbeRunID") as? String,
              let runID = UUID(uuidString: token) else {
            throw FinderGroupError.configurationMissing
        }
        self.identifier = identifier
        self.runID = runID
    }
}

package struct FinderGroupChannel: Sendable {
    private let runID: UUID
    private let directory: URL

    package init(configuration: FinderGroupConfiguration) throws {
        guard let root = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: configuration.identifier
        ) else {
            throw FinderGroupError.groupUnavailable
        }
        runID = configuration.runID
        directory = root.appending(path: "FinderProbeExchange", directoryHint: .isDirectory)
            .appending(path: runID.uuidString, directoryHint: .isDirectory)
    }

    package func publish(_ snapshot: FinderGroupSnapshot) throws {
        guard snapshot.runID == runID else { throw FinderGroupError.invalidMessage }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: .atomic)
    }

    package func readSnapshot() throws -> FinderGroupSnapshot {
        let snapshot = try JSONDecoder().decode(FinderGroupSnapshot.self, from: Data(contentsOf: snapshotURL))
        guard snapshot.runID == runID else { throw FinderGroupError.invalidMessage }
        return snapshot
    }

    package func acknowledge(_ snapshot: FinderGroupSnapshot, event: FinderGroupEvent) throws {
        guard snapshot.runID == runID else { throw FinderGroupError.invalidMessage }
        let receipt = FinderGroupReceipt(
            runID: snapshot.runID, revision: snapshot.revision, event: event,
            extensionProcessID: ProcessInfo.processInfo.processIdentifier
        )
        try JSONEncoder().encode(receipt).write(to: receiptURL(event), options: .atomic)
    }

    package func verify(_ event: FinderGroupEvent) throws -> FinderGroupReceipt {
        let snapshot = try readSnapshot()
        let receipt = try JSONDecoder().decode(FinderGroupReceipt.self, from: Data(contentsOf: receiptURL(event)))
        guard receipt.runID == runID, receipt.revision == snapshot.revision, receipt.event == event,
              receipt.extensionProcessID != ProcessInfo.processInfo.processIdentifier else {
            throw FinderGroupError.invalidMessage
        }
        return receipt
    }

    package func removeProbeData() throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        }
    }

    private var snapshotURL: URL { directory.appending(path: "settings.json") }

    private func receiptURL(_ event: FinderGroupEvent) -> URL {
        directory.appending(path: "\(event.rawValue).json")
    }
}
