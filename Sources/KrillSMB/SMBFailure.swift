import Foundation

/// Turns what libsmb2 reports (an errno and the server's NT status, 0 when the server sent none)
/// into the failure the caller sees. The status goes first: libsmb2 folds a refused login into
/// ECONNREFUSED, which by errno alone would read as an unreachable server.
enum SMBFailure {
    private static let refused: Set<UInt32> = [
        0xC000_0022, // ACCESS_DENIED
        0xC000_00CA, // NETWORK_ACCESS_DENIED
        0xC000_0064, // NO_SUCH_USER
        0xC000_006A, // WRONG_PASSWORD
        0xC000_006D, // LOGON_FAILURE
        0xC000_006E, // ACCOUNT_RESTRICTION
        0xC000_006F, // INVALID_LOGON_HOURS
        0xC000_0070, // INVALID_WORKSTATION
        0xC000_0071, // PASSWORD_EXPIRED
        0xC000_0072, // ACCOUNT_DISABLED
        0xC000_015B, // LOGON_TYPE_NOT_GRANTED
        0xC000_0224, // PASSWORD_MUST_CHANGE
        0xC000_0234, // ACCOUNT_LOCKED_OUT
    ]
    private static let lost: Set<UInt32> = [
        0xC000_00B5, // IO_TIMEOUT
        0xC000_020C, // CONNECTION_DISCONNECTED
        0xC000_020D, // CONNECTION_RESET
        0xC000_0236, // CONNECTION_REFUSED
    ]
    private static let fileIsADirectory: UInt32 = 0xC000_00BA
    private static let network: Set<Int32> = [
        ECONNREFUSED, ECONNRESET, ECONNABORTED, ETIMEDOUT, EPIPE, ENOTCONN,
        ENETUNREACH, ENETDOWN, ENETRESET, EHOSTUNREACH, EHOSTDOWN,
    ]

    static func error(code: Int32, status: UInt32) -> SMBError {
        if refused.contains(status) { return .accessDenied }
        if lost.contains(status) { return .unreachable }
        if status == fileIsADirectory { return .notFound }
        if status == 0 {
            // No answer from the server: a name that does not resolve, a refused or silent port, a broken
            // connection. Only libsmb2's own complaints about memory or arguments are something else.
            return code == ENOMEM || code == EINVAL ? .failed(status: 0, code: code) : .unreachable
        }
        switch code {
        case ENOENT, ENOTDIR: return .notFound
        case EACCES, EPERM: return .accessDenied
        case _ where network.contains(code): return .unreachable
        default: return .failed(status: status, code: code)
        }
    }
}
