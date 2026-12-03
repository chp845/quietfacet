import Darwin
import Foundation
import Synchronization
import XPC

public enum DisplayAudioChannel {
    public static let appService = "local.quietfacet.audio.channel.app"
    public static let driverService = "local.quietfacet.audio.channel.driver"
    private static let brokerIdentifier = "local.quietfacet.audio.channel"
    private static let replyQueue = DispatchQueue(label: "local.quietfacet.audio.channel.reply", qos: .userInitiated)

    private final class Reply: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var value: xpc_object_t?
    }

    public static func offer(_ buffer: SharedDisplayAudioBuffer) throws -> String {
        let token = UUID().uuidString
        let message = request(token)
        xpc_dictionary_set_value(message, "buffer", buffer.makeHandle())
        _ = try send(message, to: appService)
        return token
    }

    public static func take(_ token: String, pid: pid_t) throws -> SharedDisplayAudioBuffer {
        let message = request(token)
        xpc_dictionary_set_int64(message, "pid", Int64(pid))
        let reply = try send(message, to: driverService)
        guard let handle = xpc_dictionary_get_value(reply, "buffer") else {
            throw DisplayAudioError.channel("The audio channel did not return a buffer.")
        }
        return try SharedDisplayAudioBuffer.attach(handle)
    }

    private static func request(_ token: String) -> xpc_object_t {
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, "token", token)
        return message
    }

    private static func send(_ message: xpc_object_t, to service: String) throws -> xpc_object_t {
        let connection = xpc_connection_create_mach_service(service, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        let result = Reply()
        let brokerRequirement = "identifier \"\(brokerIdentifier)\""
        guard xpc_connection_set_peer_code_signing_requirement(connection, brokerRequirement) == 0 else {
            throw DisplayAudioError.channel("Could not configure the audio channel identity check.")
        }
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_activate(connection)
        defer { xpc_connection_cancel(connection) }
        xpc_connection_send_message_with_reply(connection, message, replyQueue) { reply in
            result.lock.withLock { result.value = reply }
            result.semaphore.signal()
        }
        guard result.semaphore.wait(timeout: .now() + .seconds(2)) == .success,
              let reply = result.lock.withLock({ result.value }), xpc_get_type(reply) == XPC_TYPE_DICTIONARY else {
            throw DisplayAudioError.channel("The audio channel service is unavailable.")
        }
        guard xpc_dictionary_get_bool(reply, "ok") else {
            throw DisplayAudioError.channel("The audio channel request was rejected.")
        }
        return reply
    }
}
