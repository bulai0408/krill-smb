import Foundation

/// Where a share lives. `port` nil means 445.
public struct SMBServer: Hashable, Sendable {
    public var host: String
    public var port: Int?
    public var share: String

    public init(host: String, port: Int? = nil, share: String) {
        self.host = host
        self.port = port
        self.share = share
    }
}

/// How to log in. Kerberos is not built in; an account logs in with NTLMv2.
public enum SMBCredentials: Hashable, Sendable {
    /// The server's guest account.
    case guest
    case account(user: String, password: String, domain: String? = nil)
}

/// One name in a directory, or the answer of `stat`.
public struct SMBEntry: Hashable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var size: UInt64
    public var modified: Date

    public init(name: String, isDirectory: Bool, size: UInt64, modified: Date) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }
}

public enum SMBError: Error, Hashable, Sendable {
    /// The share, directory or file does not exist.
    case notFound
    /// The login was refused (wrong user or password, disabled account) or the account may not open this.
    case accessDenied
    /// The server did not answer, refused the connection, or the connection broke.
    case unreachable
    /// The path is not a `/`-separated path inside the share.
    case invalidPath
    /// The session or file was closed.
    case closed
    /// `SMBFile.cancel()` stopped the read. The file stays usable.
    case cancelled
    /// Anything else: the NT status the server sent (0 when none) and the errno libsmb2 chose.
    case failed(status: UInt32, code: Int32)
}
