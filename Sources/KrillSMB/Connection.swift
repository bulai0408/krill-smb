internal import CLibSMB2
import Foundation

/// One libsmb2 context: one TCP connection, one login, one share. Calls block.
/// Not safe to share between threads; `SMBSession` and `SMBFile` hold a lock around every call.
/// The exception is `wake`, which any thread may call while a call is running, connecting included.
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
    /// A pipe `wake` writes to and the connect loop polls beside libsmb2's socket. Never drained: once
    /// woken, every later poll sees it at once.
    private var bell: (read: Int32, write: Int32) = (-1, -1)
    private var woken = false
    /// The most one read request asks for. Servers allow more; smaller requests keep a stalled link noticeable.
    private static let largestRead = 1024 * 1024

    /// Not connected yet: `connect` does that, and `wake` can already end it.
    init() throws(SMBError) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw .failed(status: 0, code: errno) }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)
        bell = (ends[0], ends[1])
    }

    convenience init(server: SMBServer, credentials: SMBCredentials, timeout: Duration) throws(SMBError) {
        try self.init()
        try connect(to: server, as: credentials, timeout: timeout)
    }

    /// Connects, logs in and mounts the share, within `timeout` in all. Throws `cancelled` when `wake` ends it.
    func connect(to server: SMBServer, as credentials: SMBCredentials, timeout: Duration) throws(SMBError) {
        var refusal = SMBError.accessDenied
        for login in Self.logins(for: credentials) {
            do throws(SMBError) {
                let context = try connect(to: server, as: login, timeout: timeout)
                let socket = dup(smb2_get_fd(context))
                if socket < 0 {
                    let code = errno
                    smb2_destroy_context(context)
                    throw .failed(status: 0, code: code)
                }
                // A wake from now on shuts the socket down; one that came before ends the connection here.
                let kept = wakeLock.withLock {
                    guard !woken else { return false }
                    self.socket = socket
                    return true
                }
                guard kept else {
                    Darwin.close(socket)
                    smb2_destroy_context(context)
                    throw .cancelled
                }
                self.context = context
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

    /// Where libsmb2's connect callback leaves its result. Outlives the context, which may still call back
    /// while it is destroyed.
    private final class Outcome {
        var finished = false
        var status: Int32 = 0
    }

    /// libsmb2's async connect, driven by a poll loop of our own that also watches the bell. Its sync
    /// `smb2_connect_share` polls only the socket, which does not exist yet while connecting, so nothing
    /// could interrupt it. The connect hands libsmb2 no buffer of ours, so giving up early is just
    /// destroying the context.
    private func connect(to server: SMBServer, as login: Login, timeout: Duration) throws(SMBError) -> OpaquePointer {
        guard let context = smb2_init_context() else { throw .failed(status: 0, code: ENOMEM) }
        let whole = timeout.components.seconds + (timeout.components.attoseconds > 0 ? 1 : 0)
        smb2_set_timeout(context, Int32(clamping: max(1, whole)))
        // NTLMSSP only. The library is built without Kerberos; this also stops it from being negotiated.
        smb2_set_authentication(context, Int32(SMB2_SEC_NTLMSSP.rawValue))
        smb2_set_user(context, login.user)
        if let password = login.password { smb2_set_password(context, password) }
        if let domain = login.domain { smb2_set_domain(context, domain) }
        let outcome = Outcome()
        do throws(SMBError) {
            try withExtendedLifetime(outcome) { () throws(SMBError) in
                try drive(context, server: server, share: server.share, user: login.user, outcome: outcome, timeout: timeout)
            }
        } catch {
            withExtendedLifetime(outcome) { smb2_destroy_context(context) }
            throw error
        }
        // A write to a connection the server dropped must fail, not kill the process.
        var on: Int32 = 1
        setsockopt(smb2_get_fd(context), SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return context
    }

    private func drive(
        _ context: OpaquePointer, server: SMBServer, share: String, user: String, outcome: Outcome, timeout: Duration,
    ) throws(SMBError) {
        if isWoken { throw .cancelled }
        let started = smb2_connect_share_async(context, Self.address(of: server), share, user, { _, status, _, data in
            guard let data else { return }
            let outcome = Unmanaged<Outcome>.fromOpaque(data).takeUnretainedValue()
            outcome.finished = true
            outcome.status = status
        }, Unmanaged.passUnretained(outcome).toOpaque())
        if started < 0 { throw failure(of: context, code: -started) }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !outcome.finished {
            let left = clock.now.duration(to: deadline)
            guard left > .zero else { throw failure(of: context, code: ETIMEDOUT) }
            let milliseconds = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000 + 1
            var fds = [
                pollfd(fd: smb2_get_fd(context), events: Int16(smb2_which_events(context)), revents: 0),
                pollfd(fd: bell.read, events: Int16(POLLIN), revents: 0),
            ]
            if poll(&fds, 2, Int32(clamping: milliseconds)) < 0 {
                guard errno == EINTR else { throw failure(of: context, code: errno) }
                continue
            }
            if fds[1].revents != 0 { throw .cancelled }
            if fds[0].revents != 0, smb2_service(context, Int32(fds[0].revents)) < 0, !outcome.finished {
                throw failure(of: context, code: ECONNRESET)
            }
        }
        if outcome.status < 0 { throw failure(of: context, code: -outcome.status) }
    }

    private func failure(of context: OpaquePointer, code: Int32) -> SMBError {
        SMBFailure.error(code: code, status: UInt32(bitPattern: smb2_get_nterror(context)))
    }

    deinit { close() }

    func close() {
        if let context {
            self.context = nil
            if !lost, !isWoken { smb2_disconnect_share(context) }
            smb2_destroy_context(context)
        }
        wakeLock.withLock {
            for descriptor in [socket, bell.read, bell.write] where descriptor >= 0 { Darwin.close(descriptor) }
            socket = -1
            bell = (-1, -1)
        }
    }

    /// Makes the call that is waiting on the server, if any, fail now instead of at the timeout. While
    /// connecting it rings the bell the connect loop polls; once connected it shuts the socket down, which
    /// libsmb2's poll sees as the server hanging up. The connection is finished after this; the call that
    /// was running, and any later one, fails. Any thread.
    func wake() {
        wakeLock.withLock {
            guard !woken else { return }
            woken = true
            if bell.write >= 0 {
                var byte: UInt8 = 1
                _ = Darwin.write(bell.write, &byte, 1)
            }
            if socket >= 0 { shutdown(socket, SHUT_RDWR) }
        }
    }

    /// Whether `wake` shut this connection down.
    var isWoken: Bool { wakeLock.withLock { woken } }

    func shares() throws(SMBError) -> [String] {
        let context = try ready()
        guard let reply = smb2_share_enum_sync(context, SMB2_SHARE_INFO_1) else { throw failure(nil) }
        defer { smb2_free_data(context, reply) }
        let entries = UnsafeBufferPointer(start: reply.pointee.share_info.info_1, count: Int(reply.pointee.entries_read))
        return entries.compactMap { entry in
            guard entry.type & 3 == SMB2_SHARE_TYPE_DISKTREE, entry.type & SMB2_SHARE_TYPE_HIDDEN == 0,
                  let name = entry.netname else { return nil }
            return String(validatingCString: name)
        }
    }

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
