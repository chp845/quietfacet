import AppKit
import DisplayControl

@MainActor
enum DeploymentProfileCleanup {
    static func checkInstalledCopy() {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == "local.quietfacet.QuietFacet", let executable = bundle.executableURL,
              let apps = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
                .first(where: { bundle.bundleURL.deletingLastPathComponent().standardizedFileURL.path == $0.standardizedFileURL.path }),
              let stamp = try? installationStamp(bundle: bundle.bundleURL, executable: executable) else { return }
        let key = "QuietFacet.ICCInspection." + apps.path
        guard UserDefaults.standard.string(forKey: key) != stamp else { return }
        Task {
            do {
                let files = try await Task.detached(priority: .utility) { try DisplayICCProfiles.retiredVirtualProfiles() }.value
                if !files.isEmpty {
                    let moved = try await NSWorkspace.shared.recycle(files)
                    guard files.allSatisfy({ moved[$0] != nil }) else { throw CocoaError(.fileWriteUnknown) }
                }
                UserDefaults.standard.set(stamp, forKey: key)
                NSLog("QuietFacet deployment ICC check: %d retired profiles moved to Trash", files.count)
            } catch {
                // A cancelled Finder operation or an incomplete display inventory is retried on the next launch.
                NSLog("QuietFacet deployment ICC check incomplete: %@", error.localizedDescription)
            }
        }
    }

    private static func installationStamp(bundle: URL, executable: URL) throws -> String {
        let manager = FileManager.default
        let app = try manager.attributesOfItem(atPath: bundle.path)
        let binary = try manager.attributesOfItem(atPath: executable.path)
        guard let directoryID = app[.systemFileNumber] as? NSNumber,
              let fileID = binary[.systemFileNumber] as? NSNumber,
              let modified = binary[.modificationDate] as? Date else { throw CocoaError(.fileReadUnknown) }
        return "\(directoryID)-\(fileID)-\(modified.timeIntervalSince1970)"
    }
}
