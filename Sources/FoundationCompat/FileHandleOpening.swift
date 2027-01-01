// Opening a file with `FileHandle` as a Mac does: Docs/mac-file-semantics.md,
// "A file held open".
//
// On a Mac a file that a process holds open can be removed and renamed, by
// that process or any other: the name goes, and the holder keeps reading and
// writing the file until it closes it. On Windows that is so only if every
// handle on the file was opened sharing deletion. Measured
// (Scripts/file-semantics-probe.swift): Windows Foundation's
// `FileHandle(forReadingAtPath:)`, `(forWritingAtPath:)` and
// `(forUpdatingAtPath:)` do not share it, so removing or renaming the file
// fails with "no permission" (NSCocoaErrorDomain 513) while the handle is
// open; its three URL initialisers do. `InputStream` and `OutputStream` do not
// either; `Data(contentsOf:)` mapped, and every write of `Data` and `String`,
// hold nothing that is in the way.
//
// So the six initialisers, which the standard overlay pins in app modules,
// open the file through WSUDarwin's `open`, which shares reading, writing and
// deletion as every descriptor does (Docs/darwin-descriptors.md), and the
// file handle takes the file over from the descriptor. A path in a Mac app's
// form or in a Mac's `/tmp` is taken as `open` takes it. When `open` fails,
// Foundation's own initialiser is called instead, so that a file that cannot
// be opened gives exactly Foundation's nil or error.
//
// What this changes for other programs: they too may remove or rename a file
// the app holds open this way, as on a Mac. A directory can be opened for
// reading, as on a Mac, where Foundation's initialisers refuse one.

extension FileHandle {
    // Foundation's initialisers of the same names without `_wsu`. Not Apple
    // API: the standard overlay pins each to the one here.

    public convenience init?(_wsuForReadingAtPath path: String) {
        guard let descriptor = Self.openSharingDeletion(path, WSUDarwin.O_RDONLY) else {
            self.init(forReadingAtPath: _wsuFileSystemPath(path))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    public convenience init?(_wsuForWritingAtPath path: String) {
        guard let descriptor = Self.openSharingDeletion(path, WSUDarwin.O_WRONLY) else {
            self.init(forWritingAtPath: _wsuFileSystemPath(path))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    public convenience init?(_wsuForUpdatingAtPath path: String) {
        guard let descriptor = Self.openSharingDeletion(path, WSUDarwin.O_RDWR) else {
            self.init(forUpdatingAtPath: _wsuFileSystemPath(path))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    public convenience init(_wsuForReadingFrom url: URL) throws {
        guard url.isFileURL, let descriptor = Self.openSharingDeletion(url._wsuPath, WSUDarwin.O_RDONLY) else {
            try self.init(forReadingFrom: _wsuFileSystemURL(url))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    public convenience init(_wsuForWritingTo url: URL) throws {
        guard url.isFileURL, let descriptor = Self.openSharingDeletion(url._wsuPath, WSUDarwin.O_WRONLY) else {
            try self.init(forWritingTo: _wsuFileSystemURL(url))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    public convenience init(_wsuForUpdating url: URL) throws {
        guard url.isFileURL, let descriptor = Self.openSharingDeletion(url._wsuPath, WSUDarwin.O_RDWR) else {
            try self.init(forUpdating: _wsuFileSystemURL(url))
            return
        }
        self.init(_wsuTakingOver: descriptor)
    }

    /// A descriptor on the file at `path`, opened by WSUDarwin, which shares
    /// deletion; nil if it cannot be opened that way. Only a file, a
    /// directory or a link to one is opened so: opening a FIFO made by
    /// `mkfifo` would begin or end its one conversation (FIFO.swift), and is
    /// left to Foundation as before.
    private static func openSharingDeletion(_ path: String, _ access: Int32) -> Int32? {
        guard !path.isEmpty else { return nil }
        var status = WSUDarwin.stat()
        guard lstat(path, &status) == 0 else { return nil }
        switch status.st_mode & WSUDarwin.S_IFMT {
        case WSUDarwin.S_IFREG, WSUDarwin.S_IFDIR, WSUDarwin.S_IFLNK: break
        default: return nil
        }
        let descriptor = WSUDarwin.open(path, access | WSUDarwin.O_CLOEXEC)
        return descriptor >= 0 ? descriptor : nil
    }

    /// A file handle that takes the file over from `descriptor`, which then
    /// goes: the file handle is the file's one owner, as Foundation's own
    /// initialisers leave it.
    private convenience init(_wsuTakingOver descriptor: Int32) {
        self.init(_wsuFileDescriptor: descriptor, closeOnDealloc: true)
        // The entry now borrows the file handle's handle; closing it closes nothing.
        WSUDarwin.close(descriptor)
    }
}
