import Foundation

/// A connection for browsing one share: list a directory, stat a path, read a small range.
///
/// Calls block until the server answers or the timeout passes, and run one at a time; call them off
/// the main thread. A file that is being played does not go through here: it gets its own connection
/// from `SMBFile`, so browsing never waits behind a read.
///
/// Paths are relative to the share with `/` between names; the empty path is the share itself.
/// Once the server stops answering every call throws `unreachable`; make a new session to try again.
public final class SMBSession: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: Connection

    /// Connects and logs in. Throws `notFound` when the server has no such share.
    public init(server: SMBServer, credentials: SMBCredentials, timeout: Duration = .seconds(15)) throws(SMBError) {
        connection = try Connection(server: server, credentials: credentials, timeout: timeout)
    }

    /// The server's visible disk shares, in server order. Opening a share may require additional permissions.
    public static func shares(
        host: String, port: Int? = nil, credentials: SMBCredentials, timeout: Duration = .seconds(15)
    ) throws(SMBError) -> [String] {
        let server = SMBServer(host: host, port: port, share: "IPC$")
        let connection = try Connection(server: server, credentials: credentials, timeout: timeout)
        return try connection.shares()
    }

    /// The names in a directory, without `.` and `..`, in the server's order.
    public func list(_ path: String) throws(SMBError) -> [SMBEntry] {
        guard SMBPath.isValid(path, allowingRoot: true) else { throw .invalidPath }
        return try locked { () throws(SMBError) in try connection.list(path) }
    }

    public func stat(_ path: String) throws(SMBError) -> SMBEntry {
        guard SMBPath.isValid(path, allowingRoot: true) else { throw .invalidPath }
        return try locked { () throws(SMBError) in try connection.stat(path) }
    }

    /// Up to `length` bytes of a file from `offset`; fewer, or none, at the end of the file.
    /// Opens and closes the file each time: meant for a subtitle or an info file, not for playback.
    public func read(_ path: String, offset: UInt64, length: Int) throws(SMBError) -> Data {
        guard SMBPath.isValid(path, allowingRoot: false) else { throw .invalidPath }
        return try locked { () throws(SMBError) in
            let file = try connection.open(path)
            defer { connection.close(file.handle) }
            return try connection.read(file.handle, offset: offset, length: length)
        }
    }

    /// Logs off and drops the connection. Later calls throw `closed`.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        connection.close()
    }

    private func locked<Value>(_ body: () throws(SMBError) -> Value) throws(SMBError) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
