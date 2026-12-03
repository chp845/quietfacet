import AppKit
import Carbon
import FinderGroupChannel
import ServiceManagement

enum LoginItemLaunch {
    static func startsInBackground(arguments: [String], event: NSAppleEventDescriptor?) -> Bool {
        if arguments.contains("--background") { return true }
        guard let event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        let loginKey = AEKeyword(keyAELaunchedAsLogInItem)
        return event.paramDescriptor(forKeyword: loginKey) != nil
            || event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == loginKey
    }
}

@MainActor
final class LoginItemSettings {
    private let language: InterfaceLanguage
    let control = SettingsSwitch()
    let status = NSTextField(wrappingLabelWithString: "")
    let approvalButton = SettingsButton(title: "", target: nil, action: nil)

    init(language: InterfaceLanguage) {
        self.language = language
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(language.text("登录时启动", "Launch at Login"))
        approvalButton.title = language.text("打开登录项设置…", "Open Login Items Settings…")
        _ = approvalButton.connect { _ in SMAppService.openSystemSettingsLoginItems() }
        control.perform = { [weak self] enabled in self?.changeRegistration(enabled) }
        refresh()
    }

    func refresh() {
        let registration = SMAppService.mainApp.status
        control.state = registration == .enabled || registration == .requiresApproval ? .on : .off
        approvalButton.isHidden = registration != .requiresApproval
        status.stringValue = switch registration {
        case .requiresApproval:
            language.text("请在系统设置中允许 QuietFacet 登录时启动。",
                          "Allow QuietFacet to launch in System Settings.")
        default:
            language.text("登录 macOS 后在后台启动。", "Start in the background when you log in to macOS.")
        }
    }

    private func changeRegistration(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled && service.status != .requiresApproval {
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            refresh()
        } catch {
            refresh()
            let alert = NSAlert(error: error)
            alert.messageText = language.text("无法更新登录项", "Could Not Update Login Item")
            if let window = control.window { alert.beginSheetModal(for: window) }
            else { alert.runModal() }
        }
    }

    static func verifyRegistrationRoundTrip() -> Bool {
        guard Bundle.main.bundleIdentifier == "local.quietfacet.QuietFacet.LifecycleVerification" else { return false }
        let service = SMAppService.mainApp
        guard service.status == .notRegistered || service.status == .notFound else { return false }
        do {
            try service.register()
            let registered = service.status == .enabled || service.status == .requiresApproval
            try service.unregister()
            let removed = service.status == .notRegistered || service.status == .notFound
            return registered && removed
        } catch {
            if service.status == .enabled || service.status == .requiresApproval { try? service.unregister() }
            NSLog("QuietFacet login item verification failed: %@", error.localizedDescription)
            return false
        }
    }
}
