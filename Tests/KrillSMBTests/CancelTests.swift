import Foundation
import KrillSMB
import Testing

/// Waking a read that waits on a server which stopped answering.
@Suite struct CancelTests {
    private let clock = ContinuousClock()

    private func open(through relay: Relay) throws -> SMBFile {
        // The timeout is far above what the tests allow, so only a wake can end the read in time.
        try SMBFile(
            server: SMBServer(host: Fixture.host, port: relay.port, share: "media"), credentials: Fixture.account,
            path: Fixture.patternPath, timeout: .seconds(15),
        )
    }

    /// Starts a read on a thread of its own, so a blocked read holds no Swift concurrency thread.
    private func reading(_ file: SMBFile, offset: Int, length: Int) -> Task<Result<Data, SMBError>, Never> {
        Task {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(returning: Result { () throws(SMBError) in
                        try file.read(offset: UInt64(offset), length: length)
                    })
                }
            }
        }
    }

    @Test func cancelEndsAStalledReadAndTheNextReadGetsTheBytes() async throws {
        let relay = try Relay()
        defer { relay.stop() }
        let file = try open(through: relay)
        #expect(try file.read(offset: 0, length: 1000) == Fixture.pattern(0..<1000))

        relay.stall()
        let stalled = reading(file, offset: 2_000_000, length: 100_000)
        try await Task.sleep(for: .milliseconds(500))
        let cancelled = clock.now
        file.cancel()
        let result = await stalled.value
        #expect(clock.now - cancelled < .seconds(1))
        #expect(throws: SMBError.cancelled) { try result.get() }

        relay.resume()
        #expect(try file.read(offset: 2_000_000, length: 100_000) == Fixture.pattern(2_000_000..<2_100_000))
        #expect(try file.read(offset: 10, length: 10) == Fixture.pattern(10..<20))
    }

    @Test func closeEndsAStalledReadWithoutWaitingForTheServer() async throws {
        let relay = try Relay()
        defer { relay.stop() }
        let file = try open(through: relay)
        relay.stall()
        let stalled = reading(file, offset: 0, length: 4096)
        try await Task.sleep(for: .milliseconds(500))
        let closing = clock.now
        file.close()
        #expect(clock.now - closing < .seconds(1))
        let result = await stalled.value
        #expect(throws: SMBError.closed) { try result.get() }
        #expect(throws: SMBError.closed) { try file.read(offset: 0, length: 1) }
    }

    /// A file whose connection a cancel woke while the server was stalled: its next read has to connect again.
    private func needingAReconnect(through relay: Relay) async throws -> SMBFile {
        let file = try open(through: relay)
        #expect(try file.read(offset: 0, length: 1000) == Fixture.pattern(0..<1000))
        relay.stall()
        let stalled = reading(file, offset: 4096, length: 4096)
        try await Task.sleep(for: .milliseconds(200))
        file.cancel()
        let result = await stalled.value
        #expect(throws: SMBError.cancelled) { try result.get() }
        return file
    }

    @Test func cancelEndsAReconnectTheServerDoesNotAnswer() async throws {
        let relay = try Relay()
        defer { relay.stop() }
        let file = try await needingAReconnect(through: relay)

        let reconnecting = reading(file, offset: 2_000_000, length: 100_000)
        try await Task.sleep(for: .milliseconds(500))
        let cancelled = clock.now
        file.cancel()
        let result = await reconnecting.value
        #expect(clock.now - cancelled < .seconds(1))
        #expect(throws: SMBError.cancelled) { try result.get() }

        relay.resume()
        #expect(try file.read(offset: 2_000_000, length: 100_000) == Fixture.pattern(2_000_000..<2_100_000))
    }

    @Test func closeEndsAReconnectTheServerDoesNotAnswer() async throws {
        let relay = try Relay()
        defer { relay.stop() }
        let file = try await needingAReconnect(through: relay)

        let reconnecting = reading(file, offset: 0, length: 4096)
        try await Task.sleep(for: .milliseconds(500))
        let closing = clock.now
        file.close()
        #expect(clock.now - closing < .seconds(1))
        let result = await reconnecting.value
        #expect(clock.now - closing < .seconds(1))
        #expect(throws: SMBError.closed) { try result.get() }
        #expect(throws: SMBError.closed) { try file.read(offset: 0, length: 1) }

        relay.resume()
        let again = try open(through: relay)
        #expect(try again.read(offset: 4096, length: 100) == Fixture.pattern(4096..<4196))
    }

    @Test func cancelWithNoReadRunningLeavesTheConnectionAlone() throws {
        let relay = try Relay()
        defer { relay.stop() }
        let file = try open(through: relay)
        file.cancel()
        file.cancel()
        #expect(try file.read(offset: 4096, length: 100) == Fixture.pattern(4096..<4196))
    }

    @Test func readsAfterACancelWhileHealthyKeepWorking() async throws {
        let file = try SMBFile(server: Fixture.server("media"), credentials: Fixture.account, path: Fixture.patternPath)
        // Cancels land at random points of busy reads: before, during and after each one.
        let cancelling = Task.detached {
            for _ in 0..<200 {
                file.cancel()
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        var good = 0
        for index in 0..<200 {
            let start = (index * 15_013) % (Fixture.patternSize - 65536)
            do {
                #expect(try file.read(offset: UInt64(start), length: 65536) == Fixture.pattern(start..<start + 65536))
                good += 1
            } catch SMBError.cancelled {
                continue
            }
        }
        await cancelling.value
        #expect(try file.read(offset: 0, length: 100) == Fixture.pattern(0..<100))
        file.close()
        #expect(good > 0)
    }
}
