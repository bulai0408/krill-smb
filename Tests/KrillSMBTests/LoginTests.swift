import Foundation
import KrillSMB
import Testing

@Suite struct LoginTests {
    @Test func guestBrowsesAGuestShare() throws {
        let session = try SMBSession(server: Fixture.server("public"), credentials: .guest)
        #expect(Set(try session.list("").map(\.name)) == ["movies", "empty"])
        let file = try SMBFile(server: Fixture.server("public"), credentials: .guest, path: Fixture.patternPath)
        #expect(try file.read(offset: 5, length: 5) == Fixture.pattern(5..<10))
    }

    @Test func guestIsRefusedOnAShareThatNeedsALogin() {
        #expect(throws: SMBError.accessDenied) {
            try SMBSession(server: Fixture.server("media"), credentials: .guest)
        }
    }

    @Test func wrongPasswordIsRefused() {
        let wrong = SMBCredentials.account(user: "krill", password: "not-the-fixture")
        #expect(throws: SMBError.accessDenied) { try SMBSession(server: Fixture.server("media"), credentials: wrong) }
        #expect(throws: SMBError.accessDenied) {
            try SMBFile(server: Fixture.server("media"), credentials: wrong, path: Fixture.patternPath)
        }
    }

    @Test func missingShareIsNotFound() {
        #expect(throws: SMBError.notFound) {
            try SMBSession(server: Fixture.server("no-such-share"), credentials: Fixture.account)
        }
    }

    @Test func closedPortIsUnreachable() throws {
        // Bind a port, then free it: nothing listens there.
        let port = try SilentListener().port
        #expect(throws: SMBError.unreachable) {
            try SMBSession(
                server: SMBServer(host: Fixture.host, port: port, share: "media"), credentials: Fixture.account,
                timeout: .seconds(3),
            )
        }
    }

    @Test func silentServerIsUnreachableWithinTheTimeout() throws {
        let listener = try SilentListener()
        let clock = ContinuousClock()
        let started = clock.now
        #expect(throws: SMBError.unreachable) {
            try SMBSession(
                server: SMBServer(host: Fixture.host, port: listener.port, share: "media"),
                credentials: Fixture.account, timeout: .seconds(2),
            )
        }
        #expect(clock.now - started < .seconds(8))
    }

    @Test func unknownHostIsUnreachable() {
        #expect(throws: SMBError.unreachable) {
            try SMBSession(
                server: SMBServer(host: "no-such-host.invalid", share: "media"), credentials: Fixture.account,
                timeout: .seconds(3),
            )
        }
    }
}
