import Foundation
import KrillSMB
import Testing

@Suite struct BrowseTests {
    @Test func listsDiskSharesWithoutOpeningOne() throws {
        let shares = try SMBSession.shares(host: Fixture.host, port: Fixture.port, credentials: Fixture.account)
        #expect(Set(shares) == ["media", "public"])
        #expect(try SMBSession.shares(host: Fixture.host, port: Fixture.port, credentials: .guest).contains("public"))
    }

    @Test func refusesAWrongPasswordWhenListingShares() {
        #expect(throws: SMBError.accessDenied) {
            try SMBSession.shares(host: Fixture.host, port: Fixture.port, credentials: .account(user: "krill", password: "wrong"))
        }
    }

    @Test func listsTheShareRootWithAnAccount() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        let entries = try session.list("")
        #expect(Set(entries.map(\.name)) == ["movies", "empty"])
        #expect(entries.allSatisfy { $0.isDirectory })
    }

    @Test func listsFilesWithSizeAndTime() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        let entries = try session.list("movies")
        #expect(Set(entries.map(\.name)) == ["pattern.bin", "notes.txt", "季"])
        let pattern = try #require(entries.first { $0.name == "pattern.bin" })
        #expect(!pattern.isDirectory)
        #expect(pattern.size == UInt64(Fixture.patternSize))
        #expect(abs(pattern.modified.timeIntervalSinceNow) < 86400)
        #expect(try session.list("movies/季").map(\.name) == ["第一集.mkv"])
        #expect(try session.list("empty").isEmpty)
    }

    @Test func statsAFileAndADirectory() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        let file = try session.stat("movies/notes.txt")
        #expect(file == SMBEntry(name: "notes.txt", isDirectory: false, size: 10, modified: file.modified))
        let directory = try session.stat("movies/季")
        #expect(directory.isDirectory)
        #expect(directory.name == "季")
        #expect(try session.stat("").isDirectory)
    }

    @Test func readsASmallRange() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        #expect(try session.read("movies/notes.txt", offset: 0, length: 4096) == Data("hello smb\n".utf8))
        #expect(try session.read(Fixture.patternPath, offset: 70000, length: 300) == Fixture.pattern(70000..<70300))
        #expect(try session.read("movies/notes.txt", offset: 10, length: 16).isEmpty)
    }

    @Test func reportsWhatIsMissing() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        #expect(throws: SMBError.notFound) { try session.list("nowhere") }
        #expect(throws: SMBError.notFound) { try session.stat("movies/nothing.mkv") }
        #expect(throws: SMBError.notFound) { try session.read("movies/nothing.mkv", offset: 0, length: 16) }
        #expect(throws: SMBError.notFound) { try session.read("movies", offset: 0, length: 16) }
        // The session survives a failed call.
        #expect(try session.stat("movies").isDirectory)
    }

    @Test(arguments: ["/movies", "movies/", "movies//notes.txt", "movies/../movies", "./movies", "movies\\notes.txt", "a\0b"])
    func refusesPathsThatAreNotInsideTheShare(path: String) throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        #expect(throws: SMBError.invalidPath) { try session.list(path) }
        #expect(throws: SMBError.invalidPath) { try session.stat(path) }
        #expect(throws: SMBError.invalidPath) { try session.read(path, offset: 0, length: 1) }
    }

    @Test func refusesCallsAfterClose() throws {
        let session = try SMBSession(server: Fixture.server("media"), credentials: Fixture.account)
        session.close()
        session.close()
        #expect(throws: SMBError.closed) { try session.list("") }
    }
}
