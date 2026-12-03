import FinderGroupChannel
import Foundation
import OSLog

enum FinderProbeMode {
    static let bundleIdentifier = "local.quietfacet.FinderProbe"
    private static let logger = Logger(subsystem: bundleIdentifier, category: "Host")

    static func run(arguments: [String]) -> Never {
        if arguments == ["--finder-probe-menu-only"] {
            exit(EXIT_SUCCESS)
        }
        var runID = "unknown"
        do {
            let configuration = try FinderGroupConfiguration(bundle: .main)
            runID = configuration.runID.uuidString
            let channel = try FinderGroupChannel(configuration: configuration)
            switch arguments.first {
            case "--finder-probe-verify":
                guard arguments.count == 2, let event = FinderGroupEvent(rawValue: arguments[1]) else {
                    throw FinderGroupError.invalidMessage
                }
                _ = try channel.verify(event)
                logger.notice("probe host verified \(event.rawValue, privacy: .public) \(runID, privacy: .public)")
            case "--finder-probe-cleanup":
                try channel.removeProbeData()
            case nil:
                try channel.publish(FinderGroupSnapshot(
                    runID: configuration.runID, menuTitle: "QuietFacet Finder 验证"
                ))
                logger.notice("probe host published settings \(runID, privacy: .public)")
            default:
                throw FinderGroupError.invalidMessage
            }
            exit(EXIT_SUCCESS)
        } catch {
            let failure = error as NSError
            logger.error("probe host failure \(runID, privacy: .public) \(failure.domain, privacy: .public) \(failure.code, privacy: .public) \(failure.localizedDescription, privacy: .public)")
            exit(EXIT_FAILURE)
        }
    }
}
