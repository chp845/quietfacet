@preconcurrency import ColorSync
import CoreGraphics
import Foundation

package enum DisplayICCSelection: Equatable, Codable, Sendable {
    case factory
    case profile(URL)
}

package struct DisplayICCProfile: Sendable {
    package let name: String
    package let url: URL
    package fileprivate(set) var equivalentURLs: Set<URL>

    package init(name: String, url: URL, equivalentURLs: Set<URL> = []) {
        self.name = name
        self.url = url
        self.equivalentURLs = equivalentURLs
    }
}

package struct DisplayICCDevice: Codable, Sendable {
    package let factoryName: String
    package let selection: DisplayICCSelection
    fileprivate let profileID: String
}

package enum DisplayICCProfiles {
    private static var deviceClass: CFString { kColorSyncDisplayDeviceClass.takeUnretainedValue() }

    package static func current(_ display: CGDirectDisplayID) -> DisplayICCDevice? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let device = ColorSyncDeviceCopyDeviceInfo(deviceClass, uuid)?.takeRetainedValue() as? [String: Any],
              let factory = device[key(kColorSyncFactoryProfiles)] as? [String: Any],
              let profileIDValue = factory[key(kColorSyncDeviceDefaultProfileID)] else { return nil }
        let id = String(describing: profileIDValue)
        let factoryProfile = factory[id] as? [String: Any]
        let custom = device[key(kColorSyncCustomProfiles)] as? [String: Any]
        let name = factoryProfile?[key(kColorSyncDeviceModeDescription)] as? String ?? ""
        let selection = profileURL(custom?[id]).map { DisplayICCSelection.profile($0) } ?? .factory
        return DisplayICCDevice(factoryName: name, selection: selection, profileID: id)
    }

    package static func installed() -> [DisplayICCProfile] {
        var profiles: [DisplayICCProfile] = []
        let options = [key(kColorSyncWaitForCacheReply): true] as CFDictionary
        withUnsafeMutablePointer(to: &profiles) { result in
            ColorSyncIterateInstalledProfilesWithOptions({ dictionary, result in
                guard let dictionary = dictionary as? [String: Any], let result,
                      let url = DisplayICCProfiles.profileURL(dictionary[DisplayICCProfiles.key(kColorSyncProfileURL)]),
                      !DisplayICCProfiles.isVirtualDisplayProfile(url),
                      let name = dictionary[DisplayICCProfiles.key(kColorSyncProfileDescription)] as? String,
                      let colorSpace = dictionary[DisplayICCProfiles.key(kColorSyncProfileColorSpace)] as? String,
                      colorSpace.trimmingCharacters(in: .whitespaces) == "RGB",
                      let profileClass = dictionary[DisplayICCProfiles.key(kColorSyncProfileClass)] as? String,
                      ["mntr", "spac"].contains(profileClass) else { return true }
                result.assumingMemoryBound(to: [DisplayICCProfile].self).pointee.append(DisplayICCProfile(name: name, url: url))
                return true
            }, nil, result, options, nil)
        }
        var seen = Set<URL>()
        let sorted = profiles.filter { seen.insert($0.url).inserted }.sorted {
            let byName = $0.name.localizedStandardCompare($1.name)
            return byName == .orderedSame ? $0.url.path < $1.url.path : byName == .orderedAscending
        }
        var distinct: [DisplayICCProfile] = []
        var indices: [Data: Int] = [:]
        for profile in sorted {
            if let key = generatedProfileContents(profile.url) {
                if let index = indices[key] {
                    distinct[index].equivalentURLs.insert(profile.url)
                    continue
                }
                indices[key] = distinct.count
            }
            distinct.append(profile)
        }
        return distinct
    }

    private static func generatedProfileName(_ url: URL) -> String? {
        guard url.isFileURL, url.pathExtension.lowercased() == "icc",
              url.standardizedFileURL.deletingLastPathComponent().path == "/Library/ColorSync/Profiles/Displays" else {
            return nil
        }
        let name = url.deletingPathExtension().lastPathComponent
        guard name.count > 37, let separator = name.dropLast(36).last, separator == "-",
              UUID(uuidString: String(name.suffix(36))) != nil else { return nil }
        return String(name.dropLast(37))
    }

    package static func isVirtualDisplayProfile(_ url: URL) -> Bool {
        let name = generatedProfileName(url)
        return name == "QuietFacet HiDPI" || name == "QuietFacet Temporary HiDPI Validation"
    }

    package static func retiredVirtualProfiles() throws -> [URL] {
        let directory = URL(filePath: "/Library/ColorSync/Profiles/Displays", directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        let candidates = try files.filter { url in
            guard isVirtualDisplayProfile(url) else { return false }
            let attributes = try url.resourceValues(forKeys: keys)
            return attributes.isRegularFile == true && attributes.isSymbolicLink == false
        }
        guard !candidates.isEmpty else { return [] }

        let online = try onlineDisplayIDs()
        var onlineUUIDs = Set<UUID>()
        for id in online {
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let value = UUID(uuidString: CFUUIDCreateString(nil, uuid) as String),
                  ColorSyncDeviceCopyDeviceInfo(deviceClass, uuid)?.takeRetainedValue() != nil else {
                throw CocoaError(.fileReadUnknown)
            }
            onlineUUIDs.insert(value)
        }
        var registered = Set<URL>()
        withUnsafeMutablePointer(to: &registered) { urls in
            ColorSyncIterateDeviceProfiles({ info, context in
                if let context, let data = info as? [String: Any],
                   let url = DisplayICCProfiles.profileURL(data[DisplayICCProfiles.key(kColorSyncDeviceProfileURL)]) {
                    context.assumingMemoryBound(to: Set<URL>.self).pointee.insert(url.resolvingSymlinksInPath())
                }
                return true
            }, urls)
        }
        guard try online == onlineDisplayIDs(), !registered.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return candidates.filter { isRetiredVirtualProfile($0, onlineUUIDs: onlineUUIDs, registered: registered) }
    }

    package static func isRetiredVirtualProfile(_ url: URL, onlineUUIDs: Set<UUID>, registered: Set<URL>) -> Bool {
        guard isVirtualDisplayProfile(url),
              let uuid = UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.suffix(36))) else {
            return false
        }
        return !onlineUUIDs.contains(uuid) && !registered.contains(url.resolvingSymlinksInPath())
    }

    private static func onlineDisplayIDs() throws -> Set<CGDirectDisplayID> {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { throw CocoaError(.fileReadUnknown) }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success, count > 0 else { throw CocoaError(.fileReadUnknown) }
        return Set(ids.prefix(Int(count)))
    }

    private static func generatedProfileContents(_ url: URL) -> Data? {
        guard generatedProfileName(url) != nil, var data = try? Data(contentsOf: url), data.count >= 128 else {
            return nil
        }
        // Creation time and the derived ICC identifier do not change the profile's color data.
        data.resetBytes(in: 24..<36)
        data.resetBytes(in: 84..<100)
        return data
    }

    package static func set(_ selection: DisplayICCSelection, on display: CGDirectDisplayID,
                            includingMirrorTarget: Bool = false) -> Bool {
        let mirrorTarget = includingMirrorTarget && CGDisplayIsOnline(display) != 0 && CGDisplayMirrorsDisplay(display) != 0
        guard CGDisplayIsActive(display) != 0 || mirrorTarget, let device = current(display),
              let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return false }
        if selection == device.selection { return true }
        let value: Any
        switch selection {
        case .factory: value = NSNull()
        case let .profile(url):
            guard isUsableProfile(url) else { return false }
            value = url as CFURL
        }
        guard ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, [device.profileID: value] as CFDictionary) else {
            return false
        }
        return current(display)?.selection == selection
    }

    package static func importProfile(_ source: URL) throws -> URL {
        guard isUsableProfile(source) else { throw CocoaError(.fileReadCorruptFile) }
        let manager = FileManager.default
        let directory = URL.libraryDirectory.appending(path: "ColorSync/Profiles", directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.deletingPathExtension().lastPathComponent
        for index in 1...1000 {
            let suffix = index == 1 ? "" : " \(index)"
            let target = directory.appending(path: "\(name)\(suffix).icc")
            do {
                try manager.copyItem(at: source, to: target)
                return target.standardizedFileURL
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    package static func isUsableProfile(_ url: URL) -> Bool {
        guard url.isFileURL, let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        // The ICC file stores FourCCs in byte order. ColorSync's copied header can expose them as host-order words.
        guard let header = try? file.read(upToCount: 20),
              header.count == 20, String(decoding: header[16..<20], as: UTF8.self) == "RGB ",
              ["mntr", "spac"].contains(String(decoding: header[12..<16], as: UTF8.self)),
              let profile = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue() else { return false }
        return ColorSyncProfileVerify(profile, nil, nil)
    }

    private static func key(_ value: Unmanaged<CFString>) -> String { value.takeUnretainedValue() as String }

    private static func profileURL(_ value: Any?) -> URL? {
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        return url?.isFileURL == true ? url?.standardizedFileURL : nil
    }
}
