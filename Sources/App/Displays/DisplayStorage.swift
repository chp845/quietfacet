import Darwin
import Foundation

package enum DisplayStorage {
    package static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "QuietFacet", directoryHint: .isDirectory)
    }
}

package final class DisplayWriteLock {
    private let descriptor: CInt

    package init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "Display.lock").path
        let handle = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard handle >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(handle)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        descriptor = handle
    }

    deinit {
        close(descriptor)
    }
}
