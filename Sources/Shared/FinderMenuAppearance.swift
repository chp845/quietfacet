import AppKit
import UniformTypeIdentifiers

package func finderCopyPathIcon() -> NSImage? {
    let workspace = NSWorkspace.shared
    guard let finder = workspace.urlForApplication(withBundleIdentifier: "com.apple.finder") else { return nil }
    let icon = workspace.icon(forFile: finder.path).copy() as? NSImage
    icon?.size = NSSize(width: 16, height: 16)
    return icon
}

package func finderNewFileIcon() -> NSImage {
    let document = NSWorkspace.shared.icon(for: .data)
    return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
        document.draw(in: bounds)
        NSColor.systemBlue.setFill()
        NSBezierPath(ovalIn: NSRect(x: 8, y: 0, width: 8, height: 8)).fill()
        NSColor.white.setFill()
        NSRect(x: 9.5, y: 3.5, width: 5, height: 1).fill()
        NSRect(x: 11.5, y: 1.5, width: 1, height: 5).fill()
        return true
    }
}
