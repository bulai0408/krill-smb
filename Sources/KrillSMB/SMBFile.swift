import Foundation

/// One file on a connection of its own, with the handle open for as long as this object lives.
///
/// Made for a player's read thread: `read` takes an offset each time, so seeking is just the next
/// read. Calls block and run one at a time; any thread may call. Once the server stops answering
/// every read throws `unreachable`; open the file again to go on.
///
/// `cancel` wakes a read that is waiting on the server, connecting again included; it throws `cancelled`
/// at once, and the next read connects and opens the file again. `close` wakes it too and does not wait
/// for it: the read drops the connection on its way out.
public final class SMBFile: @unchecked Sendable {
    /// The size when the file was opened.
    public let size: UInt64
    private let server: SMBServer
    private let credentials: SMBCredentials
    private let path: String
    private let timeout: Duration
    /// Held for the whole of a read, and by a close that no read is running for: one call at a time.
    private let lock = NSLock()
    /// Guards what `cancel` and `close` reach without `lock`: the connections and the read in progress.
    private let wakeLock = NSLock()
    /// Written under both locks, so holding either is enough to read it. nil once closed, and while a
    /// woken connection has not been replaced yet.
    private var open: (connection: Connection, handle: Connection.Handle)?
    /// The connection a read is setting up to replace a woken one, until the file is open on it.
    private var connecting: Connection?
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

    /// Makes the read that is running now throw `cancelled` without waiting for the server, also while it
    /// connects again. The file stays open: the next read connects again and goes on. With no read running
    /// this does nothing. Any thread; it does not wait for the read.
    public func cancel() {
        wakeLock.withLock {
            cancels += 1
            if reading { (connecting ?? open?.connection)?.wake() }
        }
    }

    /// Closes the file and drops the connection. A read that is running throws `closed` at once and drops
    /// the connection itself, so this never waits on the server, not even on a connect. Later reads throw `closed`.
    public func close() {
        let handedToReader = wakeLock.withLock {
            closed = true
            if reading { (connecting ?? open?.connection)?.wake() }
            return reading
        }
        guard !handedToReader else { return }
        lock.lock()
        defer { lock.unlock() }
        dropConnection()
    }

    /// Closes the open file and its connection. Holding `lock`.
    private func dropConnection() {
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
        defer {
            // A close while this read ran left the connection to it.
            if wakeLock.withLock({ reading = false; return closed }) { dropConnection() }
        }
        do throws(SMBError) {
            let (connection, handle) = try connected(since: start)
            // A cancel that came once the file was open again but before the body started woke nothing
            // the body waits on; it still ends this read. One that comes later wakes the connection in `open`.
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
    /// connecting again failed. `start` is the count of cancels when the read began.
    private func connected(since start: Int) throws(SMBError) -> (Connection, Connection.Handle) {
        if let open {
            guard open.connection.isWoken else { return open }
            wakeLock.withLock { self.open = nil }
            open.connection.close()
        }
        let connection = try Connection()
        defer { wakeLock.withLock { connecting = nil } }
        // From here a cancel or close wakes the new connection; one that came before skips connecting at all.
        let begun = wakeLock.withLock {
            guard !closed, cancels == start else { return false }
            connecting = connection
            return true
        }
        do throws(SMBError) {
            guard begun else { throw .cancelled }
            try connection.connect(to: server, as: credentials, timeout: timeout)
            let (handle, size) = try connection.open(path)
            // Another file now stands at this path: its bytes would not fit the ones read so far.
            guard size == self.size else {
                connection.close(handle)
                throw .unreachable
            }
            // A close that came while connecting woke this connection, so the open above failed; one that
            // comes from now on finds it in `open`.
            let kept = wakeLock.withLock {
                guard !closed else { return false }
                self.open = (connection, handle)
                return true
            }
            guard kept else {
                connection.close(handle)
                throw .closed
            }
            return (connection, handle)
        } catch {
            connection.close()
            throw error
        }
    }
}
