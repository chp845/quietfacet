import AppKit
import FinderGroupChannel
import FinderSync
import OSLog

@objc(QuietFacetFinderProbeController)
final class QuietFacetFinderProbeController: FIFinderSync {
    private let logger = Logger(subsystem: "local.quietfacet.FinderProbe", category: "FinderSync")
    private let watchedDirectory: URL?
    private let configuration: FinderGroupConfiguration?
    private let runID: String

    override init() {
        let bundle = Bundle(for: QuietFacetFinderProbeController.self)
        runID = bundle.object(forInfoDictionaryKey: "FinderProbeRunID") as? String ?? "unknown"
        configuration = try? FinderGroupConfiguration(bundle: bundle)
        watchedDirectory = bundle.object(forInfoDictionaryKey: "FinderProbeDirectory")
            .flatMap { $0 as? String }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        super.init()
        guard let watchedDirectory else {
            logger.error("probe configuration missing")
            return
        }
        FIFinderSyncController.default().directoryURLs = [watchedDirectory]
        logger.notice("probe extension initialized \(self.runID, privacy: .public)")
    }

    override func beginObservingDirectory(at url: URL) {
        guard url.standardizedFileURL.path == watchedDirectory?.standardizedFileURL.path else { return }
        logger.notice("probe directory observation started \(self.runID, privacy: .public)")
        acknowledge(.observation)
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForItems else {
            return nil
        }
        logger.notice("probe contextual menu requested \(self.runID, privacy: .public)")
        let sharedTitle = try? channel().readSnapshot().menuTitle
        let menu = NSMenu()
        let item = menu.addItem(
            withTitle: sharedTitle ?? "QuietFacet Finder 验证", action: #selector(probeAction), keyEquivalent: ""
        )
        item.target = self
        return menu
    }

    @objc private func probeAction() {
        logger.notice("probe contextual action invoked \(self.runID, privacy: .public)")
        acknowledge(.menuAction)
    }

    private func acknowledge(_ event: FinderGroupEvent) {
        guard configuration != nil else { return }
        do {
            let channel = try channel()
            let snapshot = try channel.readSnapshot()
            try channel.acknowledge(snapshot, event: event)
            logger.notice("probe extension acknowledged \(event.rawValue, privacy: .public) \(self.runID, privacy: .public)")
        } catch {
            let failure = error as NSError
            logger.error("probe extension group failure \(self.runID, privacy: .public) \(failure.domain, privacy: .public) \(failure.code, privacy: .public) \(failure.localizedDescription, privacy: .public)")
        }
    }

    private func channel() throws -> FinderGroupChannel {
        guard let configuration else { throw FinderGroupError.configurationMissing }
        return try FinderGroupChannel(configuration: configuration)
    }
}
