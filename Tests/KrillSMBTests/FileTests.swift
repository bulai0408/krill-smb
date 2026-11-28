import Foundation
import KrillSMB
import Testing

@Suite struct FileTests {
    private func open() throws -> SMBFile {
        try SMBFile(server: Fixture.server("media"), credentials: Fixture.account, path: Fixture.patternPath)
    }

    @Test func knowsItsSize() throws {
        #expect(try open().size == UInt64(Fixture.patternSize))
    }

    @Test func readsRangesInAnyOrder() throws {
        let file = try open()
        let size = Fixture.patternSize
        // Forward, back, far ahead, the last bytes, then the start again: one handle, no reopen.
        for start in [0, 1_000_000, 4096, 2_999_999, size - 100, 0, 65535] {
            let end = min(start + 5000, size)
            #expect(try file.read(offset: UInt64(start), length: 5000) == Fixture.pattern(start..<end))
        }
    }

    @Test func readsMoreThanOneRequestHolds() throws {
        // Samba's largest read is 8 MiB by default, the file is 3 MiB: ask for all of it and for more.
        let file = try open()
        #expect(try file.read(offset: 0, length: Fixture.patternSize) == Fixture.pattern(0..<Fixture.patternSize))
        let tail = try file.read(offset: 3_000_000, length: 10_000_000)
        #expect(tail == Fixture.pattern(3_000_000..<Fixture.patternSize))
    }

    @Test func readsNothingAtOrPastTheEnd() throws {
        let file = try open()
        #expect(try file.read(offset: UInt64(Fixture.patternSize), length: 100).isEmpty)
        #expect(try file.read(offset: UInt64(Fixture.patternSize) + 5000, length: 100).isEmpty)
        #expect(try file.read(offset: 0, length: 0).isEmpty)
    }

    @Test func readsIntoACallerBuffer() throws {
        let file = try open()
        var bytes = [UInt8](repeating: 0, count: 1000)
        let count = try bytes.withUnsafeMutableBytes { try file.read(into: $0, offset: 123_456) }
        #expect(count == 1000)
        #expect(Data(bytes) == Fixture.pattern(123_456..<124_456))
    }

    @Test func keepsWorkingWhenTheBrowseSessionCloses() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        let file = try open()
        #expect(try session.stat(Fixture.patternPath).size == file.size)
        session.close()
        #expect(try file.read(offset: 10, length: 10) == Fixture.pattern(10..<20))
    }

    @Test func servesReadsFromSeveralThreads() async throws {
        let file = try open()
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let start = index * 190_000
                    return try file.read(offset: UInt64(start), length: 20000) == Fixture.pattern(start..<start + 20000)
                }
            }
            for try await matched in group { #expect(matched) }
        }
    }

    @Test func reportsAMissingFileADirectoryAndABadPath() {
        let server = Fixture.server("media")
        #expect(throws: SMBError.notFound) {
            try SMBFile(server: server, credentials: Fixture.account, path: "movies/nothing.mkv")
        }
        #expect(throws: SMBError.notFound) { try SMBFile(server: server, credentials: Fixture.account, path: "movies") }
        #expect(throws: SMBError.invalidPath) {
            try SMBFile(server: server, credentials: Fixture.account, path: "movies\\pattern.bin")
        }
        #expect(throws: SMBError.invalidPath) { try SMBFile(server: server, credentials: Fixture.account, path: "") }
    }

    @Test func refusesReadsAfterClose() throws {
        let file = try open()
        file.close()
        #expect(throws: SMBError.closed) { try file.read(offset: 0, length: 1) }
    }
}
