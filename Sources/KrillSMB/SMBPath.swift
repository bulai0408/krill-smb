/// Paths are relative to the share: `/` between names, no empty name, no `.` or `..`, no `\` and no NUL.
/// The empty path is the share itself.
enum SMBPath {
    static func isValid(_ path: String, allowingRoot: Bool) -> Bool {
        if path.isEmpty { return allowingRoot }
        if path.unicodeScalars.contains(where: { $0 == "\\" || $0 == "\0" }) { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { name in
            !name.isEmpty && name != "." && name != ".."
        }
    }

    static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }
}
