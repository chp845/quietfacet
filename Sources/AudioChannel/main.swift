import Darwin
import Foundation
import XPC

private final class AudioChannelBroker: @unchecked Sendable {
    private struct Offer {
        let token: UUID
        let buffer: xpc_object_t
        let expires: ContinuousClock.Instant
    }

    private let queue = DispatchQueue(label: "local.quietfacet.audio.channel.control")
    private let driverLocation = "/Library/Audio/Plug-Ins/HAL/QuietFacetAudio.driver"
    private let appRequirement: String
    private let driverUID: uid_t
    private var offers: [pid_t: Offer] = [:]
    private var listeners: [xpc_connection_t] = []
    private var peers: [ObjectIdentifier: xpc_connection_t] = [:]

    init?() {
        guard let requirement = Bundle(path: driverLocation)?.object(forInfoDictionaryKey: "QuietFacetClientRequirement") as? String,
              let account = getpwnam("_coreaudiod") else { return nil }
        appRequirement = requirement
        driverUID = account.pointee.pw_uid
    }

    func run() -> Never {
        listen("local.quietfacet.audio.channel.app", isDriver: false)
        listen("local.quietfacet.audio.channel.driver", isDriver: true)
        dispatchMain()
    }

    private func listen(_ service: String, isDriver: Bool) {
        let listener = xpc_connection_create_mach_service(service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        xpc_connection_set_event_handler(listener) { [self] event in
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
            let peer = event
            let status = isDriver
                ? xpc_connection_set_peer_platform_identity_requirement(peer, "com.apple.audio.Core-Audio-Driver-Service.helper")
                : xpc_connection_set_peer_code_signing_requirement(peer, self.appRequirement)
            guard status == 0 else { xpc_connection_cancel(peer); return }
            let peerID = ObjectIdentifier(peer)
            self.peers[peerID] = peer
            xpc_connection_set_target_queue(peer, self.queue)
            xpc_connection_set_event_handler(peer) { [self] message in
                if xpc_get_type(message) == XPC_TYPE_ERROR {
                    self.peers.removeValue(forKey: peerID)
                    return
                }
                guard let peer = self.peers[peerID], xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }
                self.handle(message, from: peer, isDriver: isDriver)
            }
            xpc_connection_activate(peer)
        }
        listeners.append(listener)
        xpc_connection_activate(listener)
    }

    private func handle(_ message: xpc_object_t, from peer: xpc_connection_t, isDriver: Bool) {
        guard let reply = xpc_dictionary_create_reply(message) else { return }
        defer { xpc_connection_send_message(peer, reply) }
        guard let rawToken = xpc_dictionary_get_string(message, "token"),
              let token = UUID(uuidString: String(cString: rawToken)) else { return }
        let now = ContinuousClock.now
        offers = offers.filter { $0.value.expires > now }

        if isDriver {
            let claimedPID = xpc_dictionary_get_int64(message, "pid")
            guard xpc_connection_get_euid(peer) == driverUID, let pid = pid_t(exactly: claimedPID),
                  let offer = offers[pid], offer.token == token else { return }
            offers.removeValue(forKey: pid)
            xpc_dictionary_set_value(reply, "buffer", offer.buffer)
        } else {
            let pid = xpc_connection_get_pid(peer)
            guard pid > 0, xpc_connection_get_euid(peer) > 0,
                  let buffer = xpc_dictionary_get_value(message, "buffer"), xpc_get_type(buffer) == XPC_TYPE_SHMEM else { return }
            offers[pid] = Offer(token: token, buffer: buffer, expires: now + .seconds(3))
            queue.asyncAfter(deadline: .now() + .seconds(3)) { [weak self] in
                if self?.offers[pid]?.token == token { self?.offers.removeValue(forKey: pid) }
            }
        }
        xpc_dictionary_set_bool(reply, "ok", true)
    }
}

guard let broker = AudioChannelBroker() else { exit(EXIT_FAILURE) }
broker.run()
