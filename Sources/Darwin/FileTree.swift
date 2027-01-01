import CRT
import ShimSupport
import WinSDK

// Walking a file hierarchy: `fts_open`, `fts_read`, `fts_set`, `fts_close`.
//
// What is provided is the walk Mac code makes of a folder it is about to
// change or remove: physical (`FTS_PHYSICAL`: a link is reported as itself and
// never followed), by full paths (`FTS_NOCHDIR`: the process's working
// directory is never changed, with or without the flag), in the order the
// file system lists a folder. Each folder is visited before what is in it
// (`FTS_D`) and again after (`FTS_DP`); a folder is listed only when the walk
// moves on from its first visit, so that a caller who has just made it
// readable finds its contents. A folder that cannot be listed comes back as
// `FTS_DNR` with `fts_errno`, an item that cannot be examined as `FTS_NS`.
//
// A logical walk (`FTS_LOGICAL`, `FTS_COMFOLLOW`), an order of the caller's
// (`compar`), `FTS_XDEV`, `FTS_SEEDOT` and `fts_children` trap by name.
//
// Paths are text as the caller gave the root, with each name added after a
// slash: a path in a Mac app's form stays in it, and every call of this layer
// takes it.

// MARK: Constants

/// Follow the links named as roots.
public let FTS_COMFOLLOW: Int32 = 0x001
/// Follow every link.
public let FTS_LOGICAL: Int32 = 0x002
/// Do not change the working directory.
public let FTS_NOCHDIR: Int32 = 0x004
/// Do not examine each item. Every item is examined all the same: that is
/// how the walk tells a folder.
public let FTS_NOSTAT: Int32 = 0x008
/// Report a link as itself.
public let FTS_PHYSICAL: Int32 = 0x010
/// Report `.` and `..`.
public let FTS_SEEDOT: Int32 = 0x020
/// Stay on the root's volume.
public let FTS_XDEV: Int32 = 0x040

/// The level of a root's parent, and of a root.
public let FTS_ROOTPARENTLEVEL: Int32 = -1
public let FTS_ROOTLEVEL: Int32 = 0

/// A folder, before what is in it.
public let FTS_D: Int32 = 1
/// A folder that would make the walk go round.
public let FTS_DC: Int32 = 2
/// Anything that is not a file, a folder or a link.
public let FTS_DEFAULT: Int32 = 3
/// A folder that cannot be listed.
public let FTS_DNR: Int32 = 4
/// `.` or `..`.
public let FTS_DOT: Int32 = 5
/// A folder, after what is in it.
public let FTS_DP: Int32 = 6
/// An error.
public let FTS_ERR: Int32 = 7
/// A regular file.
public let FTS_F: Int32 = 8
public let FTS_INIT: Int32 = 9
/// An item that could not be examined.
public let FTS_NS: Int32 = 10
/// An item that was not examined, because nothing asked.
public let FTS_NSOK: Int32 = 11
/// A link.
public let FTS_SL: Int32 = 12
/// A link to nothing.
public let FTS_SLNONE: Int32 = 13
public let FTS_W: Int32 = 14

/// What `fts_set` asks of the walk for an entry.
public let FTS_AGAIN: Int32 = 1
public let FTS_FOLLOW: Int32 = 2
public let FTS_NOINSTR: Int32 = 3
public let FTS_SKIP: Int32 = 4

// MARK: Types

/// One item of a walk.
public struct FTSENT {
    public var fts_cycle: UnsafeMutablePointer<FTSENT>!
    public var fts_parent: UnsafeMutablePointer<FTSENT>!
    public var fts_link: UnsafeMutablePointer<FTSENT>!
    /// The caller's own number.
    public var fts_number: Int
    /// The caller's own pointer.
    public var fts_pointer: UnsafeMutableRawPointer!
    /// The path to reach the item by: the same as `fts_path`.
    public var fts_accpath: UnsafeMutablePointer<CChar>!
    /// The item's path, from the root as the caller gave it.
    public var fts_path: UnsafeMutablePointer<CChar>!
    public var fts_errno: Int32
    public var fts_symfd: Int32
    public var fts_pathlen: UInt16
    public var fts_namelen: UInt16
    public var fts_ino: ino_t
    public var fts_dev: dev_t
    public var fts_nlink: nlink_t
    /// 0 for a root, one more for each folder below.
    public var fts_level: Int16
    /// What the item is: `FTS_D`, `FTS_F` and the rest.
    public var fts_info: UInt16
    public var fts_flags: UInt16
    public var fts_instr: UInt16
    /// What `lstat` says of the item.
    public var fts_statp: UnsafeMutablePointer<stat>!
    /// The item's name: the first of its bytes, which follow one another.
    public var fts_name: (CChar)
}

/// A walk.
public struct FTS {
    public var fts_options: Int32
    fileprivate var walk: Unmanaged<FileTreeWalk>
}

// MARK: The calls

/// Begins a walk of the hierarchies at `paths`, which ends in nil.
public func fts_open(
    _ paths: UnsafePointer<UnsafeMutablePointer<CChar>?>!, _ options: Int32,
    _ compar: ((UnsafeMutablePointer<UnsafePointer<FTSENT>?>?, UnsafeMutablePointer<UnsafePointer<FTSENT>?>?) -> Int32)!
) -> UnsafeMutablePointer<FTS>! {
    guard let paths else {
        errno = EINVAL
        return nil
    }
    // One of the two must be given, as on a Mac.
    guard (options & FTS_LOGICAL != 0) != (options & FTS_PHYSICAL != 0) else {
        errno = EINVAL
        return nil
    }
    if options & (FTS_LOGICAL | FTS_COMFOLLOW) != 0 { unimplemented("fts_open that follows links (FTS_LOGICAL, FTS_COMFOLLOW)") }
    if options & (FTS_XDEV | FTS_SEEDOT) != 0 { unimplemented("fts_open with FTS_XDEV or FTS_SEEDOT") }
    if compar != nil { unimplemented("fts_open with an order of the caller's") }
    var roots: [String] = []
    var index = 0
    while let root = paths[index] {
        roots.append(String(cString: root))
        index += 1
    }
    let tree = UnsafeMutablePointer<FTS>.allocate(capacity: 1)
    tree.initialize(to: FTS(fts_options: options, walk: Unmanaged.passRetained(FileTreeWalk(roots: roots, options: options))))
    return tree
}

/// The next item of a walk, or nil when the walk is over (`errno` is then 0).
public func fts_read(_ tree: UnsafeMutablePointer<FTS>!) -> UnsafeMutablePointer<FTSENT>! {
    guard let tree else {
        errno = EINVAL
        return nil
    }
    return tree.pointee.walk.takeUnretainedValue().next()
}

/// Asks the walk to treat an entry otherwise: `FTS_SKIP` leaves a folder
/// unentered; `FTS_NOINSTR` takes that back.
@discardableResult
public func fts_set(_ tree: UnsafeMutablePointer<FTS>!, _ entry: UnsafeMutablePointer<FTSENT>!, _ instruction: Int32) -> Int32 {
    guard tree != nil, let entry else { return fail(EINVAL) }
    switch instruction {
    case 0, FTS_NOINSTR, FTS_SKIP:
        entry.pointee.fts_instr = UInt16(instruction == 0 ? FTS_NOINSTR : instruction)
        return 0
    case FTS_AGAIN, FTS_FOLLOW:
        unimplemented("fts_set with FTS_AGAIN or FTS_FOLLOW")
    default:
        return fail(EINVAL)
    }
}

/// The items of the folder the walk is at.
public func fts_children(_ tree: UnsafeMutablePointer<FTS>!, _ options: Int32) -> UnsafeMutablePointer<FTSENT>! {
    unimplemented()
}

/// Ends a walk and frees what it gave.
@discardableResult
public func fts_close(_ tree: UnsafeMutablePointer<FTS>!) -> Int32 {
    guard let tree else { return fail(EINVAL) }
    tree.pointee.walk.takeRetainedValue().close()
    tree.deinitialize(count: 1)
    tree.deallocate()
    return 0
}

// MARK: The walk

fileprivate final class FileTreeWalk {
    /// A folder the walk is in: its entry, its names once listed, and how far the walk is among them.
    private struct Level {
        var entry: UnsafeMutablePointer<FTSENT>
        var names: [String]?
        var next = 0
    }

    private let options: Int32
    private var roots: ArraySlice<String>
    private var levels: [Level] = []
    /// Entries the caller has had and the walk is done with: freed at the next read.
    private var finished: [UnsafeMutablePointer<FTSENT>] = []
    /// What every root has for a parent.
    private let above: UnsafeMutablePointer<FTSENT>

    init(roots: [String], options: Int32) {
        self.roots = roots[...]
        self.options = options
        above = FileTreeWalk.make(path: "", name: "", level: FTS_ROOTPARENTLEVEL, parent: nil, examine: false)
    }

    func next() -> UnsafeMutablePointer<FTSENT>? {
        for entry in finished { FileTreeWalk.free(entry) }
        finished = []

        while let level = levels.last {
            let folder = level.entry
            if level.names == nil {
                // The folder's first visit is behind: now it is listed,
                // unless the caller said to leave it unentered.
                if Int32(folder.pointee.fts_instr) == FTS_SKIP {
                    return leave(folder)
                }
                switch FileTreeWalk.list(String(cString: folder.pointee.fts_path)) {
                case .success(let names):
                    levels[levels.count - 1].names = names
                case .failure(let number):
                    levels.removeLast()
                    folder.pointee.fts_info = UInt16(FTS_DNR)
                    folder.pointee.fts_errno = number
                    finished.append(folder)
                    return folder
                }
                continue
            }
            guard level.next < level.names!.count else { return leave(folder) }
            let name = level.names![level.next]
            levels[levels.count - 1].next += 1
            let base = String(cString: folder.pointee.fts_path)
            let path = base.hasSuffix("/") || base.hasSuffix("\\") ? base + name : base + "/" + name
            return visit(FileTreeWalk.make(path: path, name: name, level: Int32(folder.pointee.fts_level) + 1, parent: folder, examine: true))
        }

        guard let root = roots.popFirst() else {
            errno = 0
            return nil
        }
        // A root's name is its path's last part; the root of a volume has none.
        let trimmed = root.count > 1 ? String(root.reversed().drop { $0 == "/" || $0 == "\\" }.reversed()) : root
        let name = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? trimmed
        return visit(FileTreeWalk.make(path: root, name: name, level: FTS_ROOTLEVEL, parent: above, examine: true))
    }

    /// Gives a new entry to the caller: a folder is entered at the next read.
    private func visit(_ entry: UnsafeMutablePointer<FTSENT>) -> UnsafeMutablePointer<FTSENT> {
        if Int32(entry.pointee.fts_info) == FTS_D {
            levels.append(Level(entry: entry))
        } else {
            finished.append(entry)
        }
        return entry
    }

    /// Gives a folder to the caller once more, after what was in it.
    private func leave(_ folder: UnsafeMutablePointer<FTSENT>) -> UnsafeMutablePointer<FTSENT> {
        levels.removeLast()
        folder.pointee.fts_info = UInt16(FTS_DP)
        finished.append(folder)
        return folder
    }

    func close() {
        for entry in finished + levels.map(\.entry) + [above] { FileTreeWalk.free(entry) }
        finished = []
        levels = []
    }

    // MARK: Entries

    /// An entry in memory of its own: the structure, then the name's bytes
    /// where `fts_name` begins, and its path and what `lstat` said beside it.
    private static func make(
        path: String, name: String, level: Int32, parent: UnsafeMutablePointer<FTSENT>?, examine: Bool
    ) -> UnsafeMutablePointer<FTSENT> {
        let nameBytes = Array(name.utf8), pathBytes = Array(path.utf8)
        let nameOffset = MemoryLayout<FTSENT>.offset(of: \FTSENT.fts_name)!
        let size = max(MemoryLayout<FTSENT>.size, nameOffset + nameBytes.count + 1)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<FTSENT>.alignment)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let entry = raw.bindMemory(to: FTSENT.self, capacity: 1)
        (raw + nameOffset).copyMemory(from: nameBytes, byteCount: nameBytes.count)

        let pathStorage = UnsafeMutablePointer<CChar>.allocate(capacity: pathBytes.count + 1)
        pathStorage.withMemoryRebound(to: UInt8.self, capacity: pathBytes.count + 1) {
            $0.update(from: pathBytes, count: pathBytes.count)
            $0[pathBytes.count] = 0
        }
        let status = UnsafeMutablePointer<stat>.allocate(capacity: 1)
        status.initialize(to: stat())

        entry.pointee.fts_parent = parent
        entry.pointee.fts_path = pathStorage
        entry.pointee.fts_accpath = pathStorage
        entry.pointee.fts_pathlen = UInt16(clamping: pathBytes.count)
        entry.pointee.fts_namelen = UInt16(clamping: nameBytes.count)
        entry.pointee.fts_level = Int16(clamping: level)
        entry.pointee.fts_instr = UInt16(FTS_NOINSTR)
        entry.pointee.fts_symfd = -1
        entry.pointee.fts_statp = status

        guard examine else {
            entry.pointee.fts_info = UInt16(FTS_NSOK)
            return entry
        }
        if lstat(pathStorage, status) != 0 {
            entry.pointee.fts_info = UInt16(FTS_NS)
            entry.pointee.fts_errno = errno
            return entry
        }
        entry.pointee.fts_ino = status.pointee.st_ino
        entry.pointee.fts_dev = status.pointee.st_dev
        entry.pointee.fts_nlink = status.pointee.st_nlink
        switch status.pointee.st_mode & S_IFMT {
        case S_IFDIR: entry.pointee.fts_info = UInt16(FTS_D)
        case S_IFLNK: entry.pointee.fts_info = UInt16(FTS_SL)
        case S_IFREG: entry.pointee.fts_info = UInt16(FTS_F)
        default: entry.pointee.fts_info = UInt16(FTS_DEFAULT)
        }
        return entry
    }

    private static func free(_ entry: UnsafeMutablePointer<FTSENT>) {
        entry.pointee.fts_path?.deallocate()
        if let status = entry.pointee.fts_statp {
            status.deinitialize(count: 1)
            status.deallocate()
        }
        UnsafeMutableRawPointer(entry).deallocate()
    }

    private enum Listing {
        case success([String])
        case failure(Int32)
    }

    /// The names in the folder at `path`, without `.` and `..`.
    private static func list(_ path: String) -> Listing {
        var data = WIN32_FIND_DATAW()
        let pattern = _wsuExtendedPath(path)
        let search = (pattern.hasSuffix("\\") ? pattern + "*" : pattern + "\\*").withCString(encodedAs: UTF16.self) {
            FindFirstFileW($0, &data)
        }
        guard let search, search != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            return code == DWORD(ERROR_FILE_NOT_FOUND) ? .success([]) : .failure(errorNumber(forWindowsError: code))
        }
        defer { FindClose(search) }
        var names: [String] = []
        repeat {
            let name = withUnsafeBytes(of: &data.cFileName) { buffer -> String in
                String(decoding: buffer.bindMemory(to: UInt16.self).prefix(while: { $0 != 0 }), as: UTF16.self)
            }
            // As the app has the name: the walk joins it to the app's own path.
            if name != ".", name != ".." { names.append(_wsuMacName(name)) }
        } while FindNextFileW(search, &data)
        let code = GetLastError()
        return code == DWORD(ERROR_NO_MORE_FILES) ? .success(names) : .failure(errorNumber(forWindowsError: code))
    }
}
