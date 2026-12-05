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

/// A TCP relay to the Samba container that can stop passing bytes on, so a server that stops
/// answering in the middle of a connection can be had on demand.
final class Relay: @unchecked Sendable {
    let port: Int
    private let listener: Int32
    private let lock = NSLock()
    private var stalled = false
    private var sockets: [Int32] = []

    init(to target: Int = Fixture.port) throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        var address = Self.loopback(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(listener, generic, length) == 0 && listen(listener, 8) == 0
                    && getsockname(listener, generic, &length) == 0
            }
        }
        guard bound else {
            close(listener)
            throw POSIXError(.EADDRNOTAVAIL)
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread { [self] in accept(to: target) }
    }

    /// From now on bytes are dropped in both directions, on every connection.
    func stall() { lock.withLock { stalled = true } }

    /// Bytes pass again; what was dropped stays dropped.
    func resume() { lock.withLock { stalled = false } }

    /// Closes the listener and every connection.
    func stop() {
        let open = lock.withLock {
            defer { sockets = [] }
            return sockets
        }
        shutdown(listener, SHUT_RDWR)
        close(listener)
        for socket in open {
            shutdown(socket, SHUT_RDWR)
            close(socket)
        }
    }

    private func accept(to target: Int) {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }
            let server = socket(AF_INET, SOCK_STREAM, 0)
            var address = Self.loopback(port: target)
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            guard connected else {
                close(client)
                close(server)
                continue
            }
            var on: Int32 = 1
            for socket in [client, server] {
                setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            }
            lock.withLock { sockets += [client, server] }
            Thread.detachNewThread { [self] in pump(from: client, to: server) }
            Thread.detachNewThread { [self] in pump(from: server, to: client) }
        }
    }

    private func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            if lock.withLock({ stalled }) { continue }
            let sent = buffer.withUnsafeBytes { bytes in
                var done = 0
                while done < count {
                    let wrote = write(destination, bytes.baseAddress! + done, count - done)
                    guard wrote > 0 else { return false }
                    done += wrote
                }
                return true
            }
            guard sent else { break }
        }
        shutdown(destination, SHUT_WR)
    }

    private static func loopback(port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr(Fixture.host)
        address.sin_port = UInt16(port).bigEndian
        return address
    }
}
