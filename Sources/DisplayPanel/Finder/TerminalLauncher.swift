import AppKit
import FinderGroupChannel

enum TerminalWindowDisposition: Equatable {
    case systemDefault
    case requestedWindow
    case requestedTab
}

struct TerminalLaunchPlan: Equatable {
    enum Delivery: Equatable {
        case openURL(URL)
        case newInstance(arguments: [String])
    }

    let delivery: Delivery
    let disposition: TerminalWindowDisposition

    static func make(choice: TerminalChoice, folder: URL, preferTab: Bool, hasWindow: Bool,
                     acceptsFolder: Bool, registeredSchemes: Set<String>) throws -> Self {
        guard folder.isFileURL, folder.path.hasPrefix("/") else { throw FileCreationError.invalidDirectory }
        switch choice {
        case .terminal:
            return Self(delivery: .openURL(folder), disposition: .systemDefault)
        case .iterm, .prompt:
            guard acceptsFolder else { throw FileCreationError.unsupportedTerminal }
            return Self(delivery: .openURL(folder), disposition: .systemDefault)
        case .kitty:
            return Self(delivery: .newInstance(arguments: ["--directory", folder.path]), disposition: .requestedWindow)
        case .ghostty:
            return Self(delivery: .newInstance(arguments: ["--working-directory=" + folder.path]), disposition: .requestedWindow)
        case .warp, .warpPreview:
            guard registeredSchemes.contains("warp") else { throw FileCreationError.unsupportedTerminal }
            let tab = preferTab && hasWindow
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let path = folder.path.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw FileCreationError.invalidDirectory
            }
            var parts = URLComponents()
            parts.scheme = "warp"
            parts.host = "action"
            parts.path = tab ? "/new_tab" : "/new_window"
            parts.percentEncodedQueryItems = [URLQueryItem(name: "path", value: path)]
            guard let url = parts.url else { throw FileCreationError.invalidDirectory }
            return Self(delivery: .openURL(url), disposition: tab ? .requestedTab : .requestedWindow)
        }
    }
}

@MainActor
enum TerminalLauncher {
    enum Readiness { case ready, missing, unverified }

    struct Verification: Codable {
        let application: TerminalChoice
        let version: String
        let build: String
    }

    private static let verified: [Verification] = {
        guard let url = Bundle.main.url(forResource: "TerminalCompatibility", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Verification].self, from: data)) ?? []
    }()

    static func readiness(_ choice: TerminalChoice) -> Readiness {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: choice.bundleIdentifier) else { return .missing }
        if choice == .terminal { return .ready }
        guard let bundle = Bundle(url: url), let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              verified.contains(where: { $0.application == choice && $0.version == version && $0.build == build }) else {
            return .unverified
        }
        return .ready
    }

    static func open(_ directory: URL, using preference: TerminalChoice, preferTab: Bool) async throws -> TerminalWindowDisposition {
        try FileCreator.verifyDirectory(directory)
        switch readiness(preference) {
        case .ready: break
        case .missing: throw CocoaError(.fileNoSuchFile)
        case .unverified: throw FileCreationError.unsupportedTerminal
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preference.bundleIdentifier),
              let bundle = Bundle(url: url) else { throw CocoaError(.fileNoSuchFile) }
        let schemes = (bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let documentTypes = (bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? [])
            .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        let plansTab = preferTab && (preference == .warp || preference == .warpPreview)
        let plan = try TerminalLaunchPlan.make(
            choice: preference, folder: directory, preferTab: preferTab,
            hasWindow: plansTab && hasOnscreenWindow(preference.bundleIdentifier),
            acceptsFolder: documentTypes.contains("public.folder") || documentTypes.contains("public.directory"),
            registeredSchemes: Set(schemes)
        )
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        switch plan.delivery {
        case .openURL(let target):
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.open([target], withApplicationAt: url, configuration: options) { app, error in
                    if let error { completion.resume(throwing: error) }
                    else if app != nil { completion.resume() }
                    else { completion.resume(throwing: CocoaError(.fileNoSuchFile)) }
                }
            }
        case .newInstance(let arguments):
            options.arguments = arguments
            options.createsNewApplicationInstance = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        }
        return plan.disposition
    }

    private static func hasOnscreenWindow(_ bundleIdentifier: String) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        let owners = Set(running.map(\.processIdentifier))
        guard !owners.isEmpty else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains {
            guard let owner = ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owners.contains(owner) else { return false }
            return ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
    }
}
