import CoreAudio
import Darwin
import Foundation
import Synchronization
import os

// Configuration runs on the HAL control path. Only the ring is accessed by render callbacks.
final class DriverAudioTransfer: @unchecked Sendable {
    private let lock = NSLock()
    private let realtimeBuffer = Atomic<UnsafeRawPointer?>(nil)
    private let inFlight = Atomic<Int>(0)
    private let maintenance = DispatchQueue(label: "local.quietfacet.audio.driver.transfer")
    private let logger = Logger(subsystem: "local.quietfacet.audio.driver", category: "Transfer")
    private let visibility: @Sendable (Bool) -> Void
    private var session: Session?
    private var monitor: DispatchSourceTimer?
    private var retired: [SharedDisplayAudioBuffer] = []

    private struct Session {
        let client: Client
        let buffer: SharedDisplayAudioBuffer
    }

    private struct Client: Equatable {
        let pid: pid_t
        let uid: uid_t
        let startedAt: timeval

        init?(pid: pid_t) {
            guard pid > 0 else { return nil }
            var request = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            let result = sysctl(&request, UInt32(request.count), &info, &size, nil, 0)
            guard result == 0, size == MemoryLayout<kinfo_proc>.size, info.kp_eproc.e_ucred.cr_uid > 0 else { return nil }
            self.pid = pid
            uid = info.kp_eproc.e_ucred.cr_uid
            startedAt = info.kp_proc.p_un.__p_starttime
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && lhs.uid == rhs.uid
                && lhs.startedAt.tv_sec == rhs.startedAt.tv_sec && lhs.startedAt.tv_usec == rhs.startedAt.tv_usec
        }

        var isRunning: Bool {
            if let current = Self(pid: pid) { return current == self }
            return kill(pid, 0) == 0 || errno == EPERM
        }
    }

    init(visibility: @escaping @Sendable (Bool) -> Void) {
        self.visibility = visibility
    }

    func configure(_ command: CFTypeRef, from pid: pid_t) -> OSStatus {
        lock.withLock {
            if let session, !session.client.isRunning { disconnect() }
            let commandType = CFGetTypeID(command)
            if commandType == CFBooleanGetTypeID(), CFEqual(command, kCFBooleanFalse) {
                guard let session else { return noErr }
                guard session.client == Client(pid: pid) else { return kAudioHardwareIllegalOperationError }
                disconnect()
                return noErr
            }

            guard let client = Client(pid: pid), session == nil || client == session?.client else {
                logger.error("Could not establish the audio client session for PID \(pid).")
                return kAudioHardwareIllegalOperationError
            }

            guard commandType == CFStringGetTypeID(), let token = command as? String else {
                return kAudioHardwareIllegalOperationError
            }
            do {
                let buffer = try DisplayAudioChannel.take(token, pid: client.pid)
                disconnect()
                session = Session(client: client, buffer: buffer)
                realtimeBuffer.store(UnsafeRawPointer(Unmanaged.passUnretained(buffer).toOpaque()),
                                     ordering: .sequentiallyConsistent)
                visibility(true)
                startMonitor()
                return noErr
            } catch {
                logger.error("Audio buffer attach failed: \(error.localizedDescription, privacy: .public)")
                return kAudioHardwareIllegalOperationError
            }
        }
    }

    func push(_ samples: UnsafePointer<Float>, frames: Int, gain: Float) {
        _ = inFlight.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { _ = inFlight.wrappingSubtract(1, ordering: .sequentiallyConsistent) }
        guard let pointer = realtimeBuffer.load(ordering: .sequentiallyConsistent) else { return }
        let buffer = Unmanaged<SharedDisplayAudioBuffer>.fromOpaque(pointer).takeUnretainedValue()
        buffer.push(samples, frames: frames, gain: gain)
    }

    // Called with the configuration lock held. A callback that has already loaded the old
    // pointer keeps its mapping alive until all in-flight readers have drained.
    private func disconnect() {
        realtimeBuffer.store(nil, ordering: .sequentiallyConsistent)
        visibility(false)
        if let session {
            retired.append(session.buffer)
            self.session = nil
            reapRetiredBuffers()
        }
        monitor?.cancel()
        monitor = nil
    }

    private func reapRetiredBuffers() {
        if inFlight.load(ordering: .sequentiallyConsistent) == 0 {
            retired.removeAll()
        } else {
            maintenance.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.reapRetiredBuffers() }
            }
        }
    }

    private func startMonitor() {
        let monitor = DispatchSource.makeTimerSource(queue: maintenance)
        monitor.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        monitor.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if let session = self.session, !session.client.isRunning { self.disconnect() }
            }
        }
        self.monitor = monitor
        monitor.resume()
    }
}
