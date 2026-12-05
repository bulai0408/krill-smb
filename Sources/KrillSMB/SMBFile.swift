import Foundation

/// One file on a connection of its own, with the handle open for as long as this object lives.
///
/// Made for a player's read thread: `read` takes an offset each time, so seeking is just the next
/// read. Calls block and run one at a time; any thread may call. Once the server stops answering
/// every read throws `unreachable`; open the file again to go on.
///
/// `cancel` wakes a read that is waiting on the server; it throws `cancelled` at once, and the next
/// read connects and opens the file again. `close` wakes it too, so closing never waits on the server.
public final class SMBFile: @unchecked Sendable {
    /// The size when the file was opened.
    public let size: UInt64
    private let server: SMBServer
    private let credentials: SMBCredentials
    private let path: String
    private let timeout: Duration
    /// Held for the whole of a read or a close: one call at a time.
    private let lock = NSLock()
    /// Guards what `cancel` and `close` reach without `lock`: the open connection and the read in progress.
    private let wakeLock = NSLock()
    /// Written under both locks, so holding either is enough to read it. nil once closed, and while a
    /// woken connection has not been replaced yet.
    private var open: (connection: Connection, handle: Connection.Handle)?
    private var reading = false
    /// Counts `cancel` calls; a read that sees it change while it runs was cancelled.
    private var cancels = 0
    private var closed = false

    /// Connects, logs in and opens `path` for reading. Throws `notFound` for a missing share or file, and for a directory.
    public init(
        server: SMBServer, credentials: SMBCredentials, path: String, timeout: Duration = .seconds(15),
    ) throws(SMBError) {
        guard SMBPath.isValid(path, allowingRoot: false) else { throw .invalidPath }
        (self.server, self.credentials, self.path, self.timeout) = (server, credentials, path, timeout)
        let connection = try Connection(server: server, credentials: credentials, timeout: timeout)
        let (handle, size) = try connection.open(path)
        self.size = size
        open = (connection, handle)
    }

    deinit { close() }

    /// Up to `length` bytes from `offset`; fewer, or none, at the end of the file.
    public func read(offset: UInt64, length: Int) throws(SMBError) -> Data {
        try call { connection, handle throws(SMBError) in try connection.read(handle, offset: offset, length: length) }
    }

    /// Fills `buffer` from `offset` and returns the number of bytes written; fewer than the buffer holds only at the end of the file.
    public func read(into buffer: UnsafeMutableRawBufferPointer, offset: UInt64) throws(SMBError) -> Int {
        try call { connection, handle throws(SMBError) in try connection.read(handle, into: buffer, offset: offset) }
    }

    /// Makes the read that is running now throw `cancelled` without waiting for the server. The file
    /// stays open: the next read connects again and goes on. With no read running this does nothing.
    /// Any thread; it does not wait for the read.
    public func cancel() {
        wakeLock.withLock {
            cancels += 1
            if reading { open?.connection.wake() }
        }
    }

    /// Closes the file and drops the connection. A read that is waiting on the server throws `closed`
    /// at once instead of holding the close up. Later reads throw `closed`.
    public func close() {
        wakeLock.withLock {
            closed = true
            if reading { open?.connection.wake() }
        }
        lock.lock()
        defer { lock.unlock() }
        let open = wakeLock.withLock {
            defer { self.open = nil }
            return self.open
        }
        guard let open else { return }
        open.connection.close(open.handle)
        open.connection.close()
    }

    private func call<Value>(
        _ body: (Connection, Connection.Handle) throws(SMBError) -> Value,
    ) throws(SMBError) -> Value {
        lock.lock()
        defer { lock.unlock() }
        let start = wakeLock.withLock {
            reading = true
            return cancels
        }
        defer { wakeLock.withLock { reading = false } }
        do throws(SMBError) {
            let (connection, handle) = try connected()
            // A cancel while connecting could not wake anything; it still ends this read. One that comes
            // later finds the connection in `open` and wakes it.
            guard wakeLock.withLock({ cancels == start }) else { throw SMBError.cancelled }
            return try body(connection, handle)
        } catch {
            let (cancelled, closed) = wakeLock.withLock { (cancels != start, self.closed) }
            if closed { throw .closed }
            if cancelled { throw .cancelled }
            throw error
        }
    }

    /// The open connection; a new one with the file opened again after `cancel` woke the old one, or after
    /// connecting again failed.
    private func connected() throws(SMBError) -> (Connection, Connection.Handle) {
        guard !wakeLock.withLock({ closed }) else { throw .closed }
        if let open {
            guard open.connection.isWoken else { return open }
            wakeLock.withLock { self.open = nil }
            open.connection.close()
        }
        let connection = try Connection(server: server, credentials: credentials, timeout: timeout)
        let (handle, size) = try connection.open(path)
        // Another file now stands at this path: its bytes would not fit the ones read so far.
        guard size == self.size else {
            connection.close(handle)
            connection.close()
            throw .unreachable
        }
        // A close that came while connecting found nothing to wake; it must not miss this connection.
        let kept = wakeLock.withLock {
            guard !closed else { return false }
            self.open = (connection, handle)
            return true
        }
        guard kept else {
            connection.close(handle)
            connection.close()
            throw .closed
        }
        return (connection, handle)
    }
}
