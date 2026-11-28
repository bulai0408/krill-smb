import Foundation

/// One file on a connection of its own, with the handle open for as long as this object lives.
///
/// Made for a player's read thread: `read` takes an offset each time, so seeking is just the next
/// read. Calls block and run one at a time; any thread may call. Once the server stops answering
/// every read throws `unreachable`; open the file again to go on.
public final class SMBFile: @unchecked Sendable {
    /// The size when the file was opened.
    public let size: UInt64
    private let lock = NSLock()
    private let connection: Connection
    private let handle: Connection.Handle

    /// Connects, logs in and opens `path` for reading. Throws `notFound` for a missing share or file, and for a directory.
    public init(
        server: SMBServer, credentials: SMBCredentials, path: String, timeout: Duration = .seconds(15),
    ) throws(SMBError) {
        guard SMBPath.isValid(path, allowingRoot: false) else { throw .invalidPath }
        connection = try Connection(server: server, credentials: credentials, timeout: timeout)
        (handle, size) = try connection.open(path)
    }

    deinit { connection.close(handle) }

    /// Up to `length` bytes from `offset`; fewer, or none, at the end of the file.
    public func read(offset: UInt64, length: Int) throws(SMBError) -> Data {
        lock.lock()
        defer { lock.unlock() }
        return try connection.read(handle, offset: offset, length: length)
    }

    /// Fills `buffer` from `offset` and returns the number of bytes written; fewer than the buffer holds only at the end of the file.
    public func read(into buffer: UnsafeMutableRawBufferPointer, offset: UInt64) throws(SMBError) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try connection.read(handle, into: buffer, offset: offset)
    }

    /// Closes the file and drops the connection. Later reads throw `closed`.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        connection.close(handle)
        connection.close()
    }
}
