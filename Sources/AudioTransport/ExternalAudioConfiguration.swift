public enum ExternalAudioConfiguration {
    public static let virtualOutputName = "QuietFacet Display Audio"
    public static let driverBundleID = "local.quietfacet.audio.driver"
    public static let deviceUID = "local.quietfacet.audio.device"
    public static let transferSelector: UInt32 = 0x71667433 // 'qft3'

    public static func targetUID(candidates: [String], systemOutput: String?, saved: String?) -> String? {
        if let systemOutput, candidates.contains(systemOutput) { return systemOutput }
        if let saved, candidates.contains(saved) { return saved }
        return candidates.count == 1 ? candidates.first : nil
    }
}
