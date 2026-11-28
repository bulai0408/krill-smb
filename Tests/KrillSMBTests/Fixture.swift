import Foundation
import KrillSMB

/// The Samba container from Tests/samba (Scripts/samba.sh up) and the files make-media.py wrote.
enum Fixture {
    static let host = "127.0.0.1"
    static let port = Int(ProcessInfo.processInfo.environment["KRILL_SMB_PORT"] ?? "") ?? 14451
    static let account = SMBCredentials.account(user: "krill", password: "krill-fixture")
    static let patternPath = "movies/pattern.bin"
    static let patternSize = 3 * 1024 * 1024 + 123

    static func server(_ share: String) -> SMBServer {
        SMBServer(host: host, port: port, share: share)
    }

    /// The bytes of `pattern.bin` in a range, computed the way make-media.py wrote them.
    static func pattern(_ range: Range<Int>) -> Data {
        Data(range.map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 8) ^ ($0 >> 16)) })
    }
}

/// A TCP port that accepts connections and never answers.
final class SilentListener {
    let port: Int
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        self.descriptor = descriptor
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, length) == 0 && listen(descriptor, 4) == 0
                    && getsockname(descriptor, generic, &length) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    deinit { close(descriptor) }
}
