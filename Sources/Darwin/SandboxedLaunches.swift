import WinSDK

// The app's sandboxed children, as far as this layer must know of them while
// they run: Docs/process-and-sandbox.md, "Kept from the child".
//
// This file is security-relevant. A sandboxed child is let into the folders
// its profile lets it write by an entry on each folder's access control
// list, which reaches whatever is made there later. A profile may also say
// what the child may not touch there: a file of a certain name, a FIFO. The
// launcher sees to what is there when the child starts. What the app makes
// there afterwards is made here, so here it is kept from the child:
//
// - a file of a kept name, made private, keeps the list it was created with
//   instead of taking its folder's, which would let the child write it;
// - a FIFO's marker keeps a list of its own in any case, and its pipe is one
//   the child could not open.
//
// Each then gets from the launcher what the child is to have of it, through
// `admit`: no more than reading.

/// One sandboxed child of this process, while it runs. Not Apple API.
public struct _WSUSandboxedLaunch: Sendable {
    /// What the child is to be let into.
    public enum Item: Sendable {
        /// A file of a kept name: the handle may read and rewrite its list.
        case keptFile
        /// A FIFO's marker file: the handle may read and rewrite its list.
        case fifo
        /// A FIFO's pipe: the handle may read and rewrite its list.
        case fifoPipe
    }

    /// The folders the child may write below, each as the system names it
    /// once every link in it is followed, in the extended-length form
    /// (`\\?\C:\...`) and without a separator at its end.
    public var writableFolders: [String]
    /// The file names the child may not write a file under, at any depth.
    public var keptNames: [String]
    /// Gives the child what it is to have of an item made below one of the
    /// folders. The handle is valid only for the length of the call.
    public var admit: @Sendable (_ handle: UnsafeMutableRawPointer, _ item: Item) -> Void

    public init(
        writableFolders: [String], keptNames: [String],
        admit: @escaping @Sendable (_ handle: UnsafeMutableRawPointer, _ item: Item) -> Void
    ) {
        self.writableFolders = writableFolders
        self.keptNames = keptNames
        self.admit = admit
    }
}

/// Tells this layer of a sandboxed child that is about to run, and returns
/// what `_wsuSandboxedLaunchEnded` takes when it has ended. Not Apple API.
public func _wsuSandboxedLaunchBegan(_ launch: _WSUSandboxedLaunch) -> Int {
    SandboxedLaunches.lock.withLock {
        SandboxedLaunches.last += 1
        SandboxedLaunches.live[SandboxedLaunches.last] = launch
        return SandboxedLaunches.last
    }
}

/// Tells this layer that a sandboxed child has ended. Not Apple API.
public func _wsuSandboxedLaunchEnded(_ token: Int) {
    SandboxedLaunches.lock.withLock { _ = SandboxedLaunches.live.removeValue(forKey: token) }
}

internal enum SandboxedLaunches {
    fileprivate static let lock = Lock()
    fileprivate static var live: [Int: _WSUSandboxedLaunch] = [:]
    fileprivate static var last = 0

    /// The running children that may write the folder the item open as
    /// `handle` is in. Nothing is asked of the system while there is none.
    static func covering(_ handle: HANDLE) -> [_WSUSandboxedLaunch] {
        let launches = lock.withLock { Array(live.values) }
        guard !launches.isEmpty, let path = PrivateFolder.finalPath(handle) else { return [] }
        return launches.filter { covers($0, path) }
    }

    /// The running children that may write the folder of the file open as
    /// `handle` and are to be kept from a file of its name.
    static func keeping(_ handle: HANDLE) -> [_WSUSandboxedLaunch] {
        let launches = lock.withLock { live.values.filter { !$0.keptNames.isEmpty } }
        guard !launches.isEmpty, let path = PrivateFolder.finalPath(handle) else { return [] }
        let name = lastComponent(of: path).lowercased()
        return launches.filter { launch in covers(launch, path) && launch.keptNames.contains { $0.lowercased() == name } }
    }

    /// Whether `path`, in the form `PrivateFolder.finalPath` gives, is below
    /// one of the folders a child may write. Names are compared without
    /// regard to case, as the file system compares them: a path that only
    /// seems to be below a folder is then kept from a child it need not be
    /// kept from, never the other way round.
    private static func covers(_ launch: _WSUSandboxedLaunch, _ path: String) -> Bool {
        let path = path.lowercased()
        return launch.writableFolders.contains { folder in
            let folder = folder.lowercased()
            return path.hasPrefix(folder) && path.dropFirst(folder.count).first == "\\"
        }
    }

    private static func lastComponent(of path: String) -> String {
        path.lastIndex(of: "\\").map { String(path[path.index(after: $0)...]) } ?? path
    }
}
