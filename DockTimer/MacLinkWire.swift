import CryptoKit
import Foundation
import Network

/// How the phone and the Mac talk when videos are sent to the Mac (Labs). Shared with the Mac receiver
/// in scripts/mac-receiver.
///
/// The two find each other on the local network (Bonjour) and talk over TLS keyed with a secret that
/// only the paired phone and Mac hold, so each proves itself to the other and nothing can be read on
/// the way. Nothing goes over the internet.
enum MacLinkWire {
    static let service = "_docktimer._tcp"
    static let skip: UInt8 = 0x53   // "S": the Mac already has this file
    static let send: UInt8 = 0x47   // "G": go ahead and send it
    static let saved: UInt8 = 0x4B  // "K": written to disk
    static let chunk = 1 << 20

    static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let identity = Data("DockTimer".utf8)
        let code = Data(HMAC<SHA256>.authenticationCode(for: identity, using: SymmetricKey(data: key)))
        let psk = code.withUnsafeBytes { DispatchData(bytes: $0) }
        let hint = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, psk as __DispatchData, hint as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,
                                                    tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// What is about to be sent: a 4-byte length, then this as JSON.
    struct Header: Codable {
        let name: String
        let size: Int64
    }

    static func frame(_ header: Header) -> Data {
        let body = (try? JSONEncoder().encode(header)) ?? Data()
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: 4) + body
    }
}

extension NWConnection {
    func sendAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    /// Exactly `count` bytes, or an error if the other side hangs up first.
    func receiveExactly(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                }
            }
        }
    }
}
