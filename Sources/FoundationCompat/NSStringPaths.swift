// Path members of `NSString` that Windows Foundation leaves out.

extension NSString {
    /// The path with the current user's home directory replaced by `~`, or
    /// the path unchanged if it is not inside the home directory.
    ///
    /// The home directory is recognised in a Mac app's form (`/C:/Users/me`,
    /// as `NSHomeDirectory()` gives it to an app) and in Windows' forms
    /// (`C:\Users\me`, `C:/Users/me`), without regard to case, in the
    /// spelling Windows keeps for it and in the disk's. It is the one
    /// `CFFIXED_USER_HOME` fixes, when that is set. What follows `~` is
    /// written with forward slashes, as a Mac writes it. See PathForm.swift.
    public var abbreviatingWithTildeInPath: String {
        let path = self as String
        // Windows paths compare without regard to case or to which slash is used.
        // A path in a Mac's /tmp is kept as written, as a Mac keeps it.
        func comparable(_ text: String) -> String {
            _wsuWin32DrivePath(text).replacingOccurrences(of: "\\", with: "/")
        }
        let written = comparable(path)
        // The home `CFFIXED_USER_HOME` fixes, when it is set, is the only one
        // (DirectoryLookups.swift).
        let homes = _wsuFixedHomeDirectory().map { [$0, _wsuNSHomeDirectory()] } ?? [NSHomeDirectory(), _wsuNSHomeDirectory()]
        for candidate in homes {
            var home = comparable(candidate)
            while home.count > 1, home.hasSuffix("/") { home.removeLast() }
            guard !home.isEmpty, written.count >= home.count,
                  String(written.prefix(home.count)).caseInsensitiveCompare(home) == .orderedSame else { continue }
            let rest = written.dropFirst(home.count)
            guard rest.isEmpty || rest.first == "/" else { continue }
            return "~" + rest
        }
        return path
    }
}
