import AppKit
import DisplayControl
import VirtualDisplayHost

let arguments = CommandLine.arguments
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-host" {
    guard arguments.count == 4, let width = UInt32(arguments[2]), let height = UInt32(arguments[3]) else { exit(2) }
    exit(QuietFacetRunVirtualDisplayHost(width, height))
}
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-mirror" {
    guard arguments.count == 6, let target = UInt32(arguments[2]), let source = UInt32(arguments[3]),
          let width = Int(arguments[4]), let height = Int(arguments[5]) else { exit(2) }
    exit(DellHiDPIMirror.configureMirror(target: target, source: source, width: width, height: height) ? 0 : 1)
}
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-check" {
    guard arguments.count == 6, let target = UInt32(arguments[2]), let source = UInt32(arguments[3]),
          let width = Int(arguments[4]), let height = Int(arguments[5]) else { exit(2) }
    exit(DellHiDPIMirror.verifyMirror(target: target, source: source, width: width, height: height) ? 0 : 1)
}
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-color" {
    guard arguments.count == 7, let target = UInt32(arguments[2]), let source = UInt32(arguments[3]),
          let width = Int(arguments[4]), let height = Int(arguments[5]),
          let payload = Data(base64Encoded: arguments[6]),
          let request = try? JSONDecoder().decode(DellMirrorColor.Request.self, from: payload),
          let result = DellMirrorColor.perform(request, target: target, source: source, width: width, height: height),
          let data = try? JSONEncoder().encode(result) else { exit(1) }
    FileHandle.standardOutput.write(data)
    exit(0)
}
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-stop" {
    guard arguments.count == 9, let target = UInt32(arguments[2]), let source = UInt32(arguments[3]),
          let width = Int(arguments[4]), let height = Int(arguments[5]),
          let pixelWidth = Int(arguments[6]), let pixelHeight = Int(arguments[7]), let rate = Double(arguments[8]) else { exit(2) }
    let original = DisplayModeValue(width: width, height: height, pixelWidth: pixelWidth, pixelHeight: pixelHeight, refreshRate: rate)
    exit(DellHiDPIMirror.restoreTarget(target, from: source, original: original) ? 0 : 1)
}
if arguments.dropFirst().first == "--quietfacet-virtual-hidpi-detach" {
    guard arguments.count == 4, let target = UInt32(arguments[2]), let source = UInt32(arguments[3]) else { exit(2) }
    exit(DellHiDPIMirror.detachTarget(target, from: source) ? 0 : 1)
}
if arguments.dropFirst().first == "--quietfacet-dell-native-mode" {
    guard let target = arguments.dropFirst(2).first.flatMap(UInt32.init),
          ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
          CGDisplayVendorNumber(target) == 0x10ac, CGDisplayModelNumber(target) == 0xd0da,
          CGDisplayIsInMirrorSet(target) == 0 else { exit(2) }
    if arguments.count == 8 {
        guard let width = Int(arguments[3]), let height = Int(arguments[4]),
              let pixelWidth = Int(arguments[5]), let pixelHeight = Int(arguments[6]), let rate = Double(arguments[7]) else { exit(2) }
        let mode = DisplayModeValue(width: width, height: height, pixelWidth: pixelWidth, pixelHeight: pixelHeight, refreshRate: rate)
        exit(DisplayModes.offers(mode, on: target) && DisplayModes.switchTo(mode, on: target) ? 0 : 1)
    }
    guard arguments.count == 3, let mode = DisplayModes.current(target),
          let data = try? JSONEncoder().encode(mode) else { exit(1) }
    FileHandle.standardOutput.write(data)
    exit(0)
}

if Bundle.main.bundleIdentifier == FinderProbeMode.bundleIdentifier {
    FinderProbeMode.run(arguments: Array(CommandLine.arguments.dropFirst()))
}

let application = NSApplication.shared
let delegate: any NSApplicationDelegate
switch Bundle.main.bundleIdentifier {
case "local.quietfacet.QuietFacet.CaptureAcceptance", "local.quietfacet.QuietFacet.CaptureStressAcceptance":
    delegate = CaptureAcceptanceDelegate()
case "local.quietfacet.QuietFacet.CaptureFixture", "local.quietfacet.QuietFacet.CrossAppFixture":
    delegate = CaptureFixtureDelegate()
default:
    delegate = DisplayPanelDelegate()
}
application.delegate = delegate
application.setActivationPolicy(delegate is DisplayPanelDelegate ? .accessory : .regular)
application.run()
