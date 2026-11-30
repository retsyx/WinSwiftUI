// Path members of `NSString` that Windows Foundation leaves out.

extension NSString {
    /// The path with the current user's home directory replaced by `~`, or
    /// the path unchanged if it is not inside the home directory.
    public var abbreviatingWithTildeInPath: String {
        let path = self as String
        var home = NSHomeDirectory()
        while home.count > 1, let last = home.last, last == "/" || last == "\\" { home.removeLast() }
        guard !home.isEmpty, path.count >= home.count else { return path }

        // Windows paths compare without regard to case or to which slash is used.
        func comparable<Text: StringProtocol>(_ text: Text) -> String {
            text.replacingOccurrences(of: "\\", with: "/").lowercased()
        }
        let rest = path.dropFirst(home.count)
        guard comparable(path.prefix(home.count)) == comparable(home),
              rest.isEmpty || rest.first == "/" || rest.first == "\\" else { return path }
        return "~" + rest
    }
}
