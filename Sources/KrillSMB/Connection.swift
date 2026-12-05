internal import CLibSMB2
import Foundation

/// One libsmb2 context: one TCP connection, one login, one share. Calls block.
/// Not safe to share between threads; `SMBSession` and `SMBFile` hold a lock around every call.
/// The exception is `wake`, which any thread may call while a call is running.
final class Connection {
    typealias Handle = OpaquePointer

    private var context: OpaquePointer?
    /// Set once the server stops answering: later calls fail at once and teardown skips the goodbye.
    private var lost = false
    /// `wake` and `close` meet here; nothing else is touched from another thread.
    private let wakeLock = NSLock()
    /// A descriptor of our own for the connection's socket, made with `dup`. libsmb2 closes its descriptor
    /// when the connection fails, and the number can then belong to someone else's file; this one stays ours
    /// until `close`, so shutting it down only ever reaches this connection.
    private var socket: Int32 = -1
    private var woken = false
    /// The most one read request asks for. Servers allow more; smaller requests keep a stalled link noticeable.
    private static let largestRead = 1024 * 1024

    init(server: SMBServer, credentials: SMBCredentials, timeout: Duration) throws(SMBError) {
        var refusal = SMBError.accessDenied
        for login in Self.logins(for: credentials) {
            do throws(SMBError) {
                (context, socket) = try Self.connect(to: server, as: login, timeout: timeout)
                return
            } catch .accessDenied {
                refusal = .accessDenied
            }
        }
        throw refusal
    }

    private struct Login {
        var user: String
        /// nil asks for an anonymous session.
        var password: String?
        var domain: String?
    }

    /// What to try, in order; the next one is tried only when the server refuses the one before.
    /// Guest goes first as the account named guest with an empty password, which is what Windows
    /// expects, then as an anonymous session, which Samba maps to its guest account even when the
    /// machine has a real user called guest.
    private static func logins(for credentials: SMBCredentials) -> [Login] {
        switch credentials {
        case .guest: [Login(user: "guest", password: ""), Login(user: "", password: nil)]
        case let .account(user, password, domain): [Login(user: user, password: password, domain: domain)]
        }
    }

    private static func connect(to server: SMBServer, as login: Login, timeout: Duration) throws(SMBError) -> (OpaquePointer, Int32) {
        guard let context = smb2_init_context() else { throw .failed(status: 0, code: ENOMEM) }
        let whole = timeout.components.seconds + (timeout.components.attoseconds > 0 ? 1 : 0)
        smb2_set_timeout(context, Int32(clamping: max(1, whole)))
        // NTLMSSP only. The library is built without Kerberos; this also stops it from being negotiated.
        smb2_set_authentication(context, Int32(SMB2_SEC_NTLMSSP.rawValue))
        smb2_set_user(context, login.user)
        if let password = login.password { smb2_set_password(context, password) }
        if let domain = login.domain { smb2_set_domain(context, domain) }
        let result = smb2_connect_share(context, address(of: server), server.share, login.user)
        if result < 0 {
            let status = UInt32(bitPattern: smb2_get_nterror(context))
            smb2_destroy_context(context)
            throw SMBFailure.error(code: -result, status: status)
        }
        // A write to a connection the server dropped must fail, not kill the process.
        var on: Int32 = 1
        setsockopt(smb2_get_fd(context), SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let socket = dup(smb2_get_fd(context))
        if socket < 0 {
            let code = errno
            smb2_destroy_context(context)
            throw .failed(status: 0, code: code)
        }
        return (context, socket)
    }

    deinit { close() }

    func close() {
        if let context {
            self.context = nil
            if !lost, !isWoken { smb2_disconnect_share(context) }
            smb2_destroy_context(context)
        }
        wakeLock.withLock {
            if socket >= 0 { Darwin.close(socket) }
            socket = -1
        }
    }

    /// Makes the call that is waiting on the server, if any, fail now instead of at the timeout:
    /// shuts the socket down, which libsmb2's poll sees as the server hanging up. The connection is
    /// finished after this; the call that was running, and any later one, fails. Any thread.
    func wake() {
        wakeLock.withLock {
            guard socket >= 0, !woken else { return }
            woken = true
            shutdown(socket, SHUT_RDWR)
        }
    }

    /// Whether `wake` shut this connection down.
    var isWoken: Bool { wakeLock.withLock { woken } }

    func list(_ path: String) throws(SMBError) -> [SMBEntry] {
        let context = try ready()
        guard let directory = smb2_opendir(context, path) else { throw failure(nil) }
        defer { smb2_closedir(context, directory) }
        var entries: [SMBEntry] = []
        while let item = smb2_readdir(context, directory) {
            let name = String(cString: item.pointee.name)
            if name != ".", name != ".." { entries.append(Self.entry(name, item.pointee.st)) }
        }
        return entries
    }

    func stat(_ path: String) throws(SMBError) -> SMBEntry {
        let context = try ready()
        var info = smb2_stat_64()
        let result = smb2_stat(context, path, &info)
        if result < 0 { throw failure(-result) }
        return Self.entry(SMBPath.name(of: path), info)
    }

    /// Opens a file for reading. A directory is refused the way a missing file is.
    func open(_ path: String) throws(SMBError) -> (handle: Handle, size: UInt64) {
        let context = try ready()
        guard let handle = smb2_open(context, path, O_RDONLY) else { throw failure(nil) }
        var info = smb2_stat_64()
        let result = smb2_fstat(context, handle, &info)
        if result < 0 || info.smb2_type == UInt32(SMB2_TYPE_DIRECTORY) {
            let error = result < 0 ? failure(-result) : SMBError.notFound
            close(handle)
            throw error
        }
        return (handle, info.smb2_size)
    }

    func close(_ handle: Handle) {
        guard let context, !lost, !isWoken else { return }
        smb2_close(context, handle)
    }

    /// Fills `buffer` from `offset`; returns how many bytes there were, fewer than asked only at the end of the file.
    func read(_ handle: Handle, into buffer: UnsafeMutableRawBufferPointer, offset: UInt64) throws(SMBError) -> Int {
        let context = try ready()
        guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        let largest = min(Self.largestRead, max(1, Int(smb2_get_max_read_size(context))))
        var done = 0
        while done < buffer.count {
            let count = min(buffer.count - done, largest)
            krill_smb2_clear_error(context)
            let result = smb2_pread(context, handle, base + done, UInt32(count), offset + UInt64(done))
            if result < 0 { throw failure(-result) }
            if result == 0 { break }
            done += Int(result)
        }
        return done
    }

    func read(_ handle: Handle, offset: UInt64, length: Int) throws(SMBError) -> Data {
        guard length > 0 else { return Data() }
        var data = Data(count: length)
        var error: SMBError?
        let count = data.withUnsafeMutableBytes { buffer -> Int in
            do throws(SMBError) {
                return try read(handle, into: buffer, offset: offset)
            } catch let caught {
                error = caught
                return 0
            }
        }
        if let error { throw error }
        data.count = count
        return data
    }

    /// The context with its last error forgotten, so the status read after the next call belongs to that call.
    private func ready() throws(SMBError) -> OpaquePointer {
        guard let context else { throw .closed }
        if lost { throw .unreachable }
        krill_smb2_clear_error(context)
        return context
    }

    /// The failure of the call that just returned. `code` is nil for calls that only return a null pointer.
    private func failure(_ code: Int32?) -> SMBError {
        let status = UInt32(bitPattern: smb2_get_nterror(context))
        let error = SMBFailure.error(code: code ?? (status == 0 ? EIO : nterror_to_errno(status)), status: status)
        if error == .unreachable { lost = true }
        return error
    }

    private static func entry(_ name: String, _ info: smb2_stat_64) -> SMBEntry {
        let seconds = TimeInterval(info.smb2_mtime) + TimeInterval(info.smb2_mtime_nsec) / 1_000_000_000
        return SMBEntry(
            name: name, isDirectory: info.smb2_type == UInt32(SMB2_TYPE_DIRECTORY), size: info.smb2_size,
            modified: Date(timeIntervalSince1970: seconds),
        )
    }

    /// `host:port` the way libsmb2 parses it; an IPv6 literal goes in brackets.
    private static func address(of server: SMBServer) -> String {
        let host = server.host.contains(":") && !server.host.hasPrefix("[") ? "[\(server.host)]" : server.host
        return server.port.map { "\(host):\($0)" } ?? host
    }
}
