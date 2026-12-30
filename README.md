# KrillSMB

An SMB2/3 client for Apple platforms: [libsmb2](https://github.com/sahlberg/libsmb2) and a thin Swift
wrapper, built as one dynamic framework (`KrillSMB.xcframework`) for iOS, tvOS and macOS.

It does what a media player needs from a file server and nothing else: list shares, browse a share, and read a
file by range over a connection that stays open.

## Use

```swift
import KrillSMB

let server = SMBServer(host: "nas.local", share: "media")
let login = SMBCredentials.account(user: "me", password: "…")   // or .guest

// List visible disk shares before choosing one.
let shares = try SMBSession.shares(host: server.host, credentials: login)

// Browsing: one connection for listing, stat and small reads.
let session = try SMBSession(server: server, credentials: login)
for entry in try session.list("movies") { print(entry.name, entry.isDirectory, entry.size) }
let subtitle = try session.read("movies/film.srt", offset: 0, length: 1 << 20)

// Playing: each file has a connection of its own and keeps its handle open.
let file = try SMBFile(server: server, credentials: login, path: "movies/film.mkv")
let head = try file.read(offset: 0, length: 65536)
let tail = try file.read(offset: file.size - 65536, length: 65536)
```

- Calls block until the server answers or the timeout passes (15 seconds unless you say otherwise).
  Call them off the main thread. Each object takes one call at a time and is safe to use from any thread.
- Paths are relative to the share, with `/` between names. The empty path is the share itself.
  A path with an empty name, `.`, `..`, `\` or NUL is refused with `SMBError.invalidPath`.
- Login is NTLMv2 with an account, or guest. There is no Kerberos. Guest is tried as the account
  `guest` with an empty password, then as an anonymous session.
- Failures are `SMBError`: `notFound` (no such share, directory or file), `accessDenied` (the login
  was refused, or the account may not open this), `unreachable` (no answer, refused, or the
  connection broke), and `failed(status:code:)` for the rest.
- After `unreachable` the object stays failed. Make a new one to try again.
- `SMBFile.cancel()`, from any thread, makes the read that is waiting on the server throw `cancelled`
  at once instead of at the timeout, also while that read is connecting again. It shuts that
  connection's socket down, or ends the connect; the file stays usable and the next read connects and
  opens it again. `close()` wakes a running read the same way, which then throws `closed` and drops the
  connection itself, so closing never waits on the server, not even on a connect. Looking the host name
  up is the one step nothing can interrupt: a read stuck there ends when the lookup does.
- Connecting, logging in and mounting the share must all fit in the timeout together.

## Pin it

Releases carry `KrillSMB-<version>.xcframework.zip` and its SHA-256. In a Swift package:

```swift
.binaryTarget(
    name: "KrillSMB",
    url: "https://github.com/<owner>/krill-smb/releases/download/<version>/KrillSMB-<version>.xcframework.zip",
    checksum: "<sha256 from the release notes>"
)
```

The framework is built with library evolution, so it does not need the compiler that built it.
Minimum systems: iOS 18, tvOS 18, macOS 15.

## Build and test

| Command | What it does |
|---|---|
| `Scripts/test.sh` | Checks that the old product name is gone, runs the artifact check's canaries, checks the vendored tree, starts Samba in a container, runs the tests against it, stops it |
| `Scripts/build-xcframework.sh <version>` | Builds the five slices from HEAD at a fixed path outside any home directory, with code coverage off; zips the XCFramework without macOS metadata files and checks the zip; prints its SHA-256 |
| `Scripts/test.sh --artifact` | Checks `build/KrillSMB-<version>.xcframework.zip`, then runs the same tests linked against `build/KrillSMB.xcframework` |
| `Scripts/check-artifact.py <zip>` | Fails if the published zip lacks a slice or a slice's binary, carries coverage instrumentation, a path on the builder's machine (home, temporary or volume directory, in UTF-8, JSON or UTF-16) or the builder's account name, or macOS metadata files; `--canaries` checks it blocks and passes what it should |
| `Scripts/vendor-libsmb2.sh` | Copies libsmb2 at the commit in `libsmb2.lock` into `Sources/CLibSMB2/libsmb2` |
| `Scripts/check-vendor.py` | Compares that tree with the digest in `libsmb2.lock` |
| `Scripts/check-old-name.py` | Fails if the product's name from before it became Krill is in any path, file, zip member or base64 run in the repository; `--canaries` checks it blocks and passes what it should |

The tests need Docker and Xcode. They talk to a Samba server on `127.0.0.1:14451`
(`KRILL_SMB_PORT` changes the port) with one share that needs a login and one for guests; the
account exists only in that container. They cover listing, stat, range reads in any order, reads
past the end, guest and account login, a wrong password, a missing share, a closed port, a server
that never answers, a host name that does not resolve, and cancelling or closing a read that a server
stopped answering in the middle of, or while it connects again (through a relay in the tests that
drops the bytes).

## libsmb2

`libsmb2.lock` names the release, the commit and a digest of the vendored tree. The tree is
upstream's `lib/` and `include/` as they are, with `include/apple/config.h`, so Kerberos is
compiled out and only the built-in NTLMSSP is used. To move to another release, change `tag` and
`commit` in the lock, run `Scripts/vendor-libsmb2.sh`, then `Scripts/test.sh`.

## Licence

libsmb2 is under the GNU Lesser General Public License, version 2.1 or later; so is the wrapper.
See `LICENSE` and `NOTICE.md`.

An application that links the framework may ship under its own terms if it follows section 6 of the
licence: allow modification for the customer's own use and reverse engineering to debug it, say
prominently that it uses libsmb2, supply the licence text, and do one of the things section 6 lists
(a to e). This repository covers the source half of that: the exact source and build scripts for
every released framework. Which of a to e an application relies on is for its publisher to decide;
a framework inside a signed application bundle is not plainly the shared library of 6(b).
