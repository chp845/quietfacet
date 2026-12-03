import AppKit
import Carbon
import FinderGroupChannel
import Foundation

enum CaptureMode: String, Codable, CaseIterable {
    case region, window, screen, fixed, previous, delayed

    func title(_ language: InterfaceLanguage) -> String {
        switch self {
        case .region: language.text("区域截图", "Capture Region")
        case .window: language.text("窗口截图", "Capture Window")
        case .screen: language.text("全屏截图", "Capture Screen")
        case .fixed: language.text("固定尺寸", "Fixed Size")
        case .previous: language.text("上次区域", "Previous Region")
        case .delayed: language.text("延时全屏", "Timed Capture")
        }
    }

    var standardChord: KeyChord {
        let keys = [kVK_ANSI_A, kVK_ANSI_W, kVK_ANSI_S, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_D]
        let labels = ["A", "W", "S", "F", "R", "D"]
        let index = Self.allCases.firstIndex(of: self) ?? 0
        return KeyChord(code: UInt32(keys[index]), modifiers: UInt32(controlKey | shiftKey), key: labels[index])
    }

    var icon: String {
        switch self {
        case .region: "viewfinder"
        case .window: "macwindow"
        case .screen: "display"
        case .fixed: "squareshape.split.2x2"
        case .previous: "clock.arrow.circlepath"
        case .delayed: "timer"
        }
    }
}

struct KeyChord: Codable, Sendable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    var label: String {
        let parts: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return parts.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key
    }
}

enum AppAppearance: String, Codable, CaseIterable { case system, light, dark }
enum CaptureOutputMode: String, Codable, CaseIterable { case edit, copy, save }

struct CaptureHintColor: Codable, Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init?(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        red = min(1, max(0, color.redComponent))
        green = min(1, max(0, color.greenComponent))
        blue = min(1, max(0, color.blueComponent))
    }

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    var prefersLightBackground: Bool {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) < 0.18
    }
}

struct AppPreferences: Codable {
    var language: InterfaceLanguage = .system
    var appearance: AppAppearance = .system
    var statusIcon = true
    var menuCaptures: Set<CaptureMode> = [.region, .window, .screen]
    var menuDithering = true
    var menuUniformity = true
    var afterCapture: CaptureOutputMode = .edit
    var width = 400
    var height = 300
    var delay = 3
    var captureHintColor: CaptureHintColor?
    var shortcuts = Dictionary(uniqueKeysWithValues: CaptureMode.allCases.map { ($0, $0.standardChord) })
    var finder = FinderPreferences()

    static func load() -> AppPreferences {
        guard let data = UserDefaults.standard.data(forKey: "QuietFacet.Preferences"),
              let preferences = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return preferences
    }

    func save() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "QuietFacet.Preferences")
    }
}

extension KeyChord {
    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }
}
