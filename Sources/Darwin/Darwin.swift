// WSUDarwin: stands in for Apple's Darwin module, the POSIX and Darwin C API.
//
// What this module is built on, designed in Docs/darwin-descriptors.md:
//
// - A file descriptor names an entry in this module's own table
//   (DescriptorTable.swift), over a Win32 handle. The C runtime has
//   descriptors of its own, which no function here makes, uses or closes.
//   Foundation's `FileHandle` is tied in by FoundationCompat, through the
//   underscored functions at the end of DescriptorTable.swift.
// - `errno` is the C runtime's, and the `E...` constants have the C runtime's
//   values, so that `NSError(domain: NSPOSIXErrorDomain, code: Int(errno))`
//   means the same thing to Foundation as it does here.
// - The C runtime is imported, never re-exported: re-exporting it would make
//   even a qualified `Darwin.close` ambiguous. An app sees the C runtime's own
//   `close`, `read`, `stat` and so on through Foundation, so each name that is
//   declared in both places is pinned to this module's by
//   `Overlay/Standard/DarwinPins.swift`.
// - Owners and permission bits are computed from each object's security
//   descriptor (Security.swift). Nothing is assumed to be private.
//
// Signatures follow the Swift view of Apple's headers.
// Owners: work packages 1.5A (declarations) and 2.2 (the working layer).

// MARK: Scalar types

/// File permission bits and file type, as in `stat.st_mode`.
public typealias mode_t = UInt16
/// A file offset or size in bytes.
public typealias off_t = Int64
/// A process identifier.
public typealias pid_t = Int32
/// A byte count, or -1 for an error.
public typealias ssize_t = Int
/// A user identifier.
public typealias uid_t = UInt32
/// A group identifier.
public typealias gid_t = UInt32
/// A device identifier.
public typealias dev_t = Int32
/// A file serial number.
public typealias ino_t = UInt64
/// A count of hard links.
public typealias nlink_t = UInt16
/// A count of 512-byte blocks.
public typealias blkcnt_t = Int64
/// A processor architecture, as in <mach/machine.h>.
public typealias cpu_type_t = Int32

/// Any architecture.
public let CPU_TYPE_ANY: cpu_type_t = -1
public let CPU_TYPE_X86_64: cpu_type_t = 0x0100_0007
public let CPU_TYPE_ARM64: cpu_type_t = 0x0100_000C
/// A preferred I/O block size.
public typealias blksize_t = Int32
/// The number of entries passed to `poll`.
public typealias nfds_t = UInt32
/// A signal handler, as `signal` takes and returns it.
public typealias sig_t = @convention(c) (Int32) -> Void
/// Flags for `copyfile`.
public typealias copyfile_flags_t = UInt32
/// The opaque state object of `copyfile`.
public typealias copyfile_state_t = OpaquePointer

/// A time as seconds and nanoseconds.
public struct timespec: Sendable, Hashable {
    public var tv_sec: Int
    public var tv_nsec: Int

    public init() {
        tv_sec = 0
        tv_nsec = 0
    }

    public init(tv_sec: Int, tv_nsec: Int) {
        self.tv_sec = tv_sec
        self.tv_nsec = tv_nsec
    }
}

/// What `stat`, `lstat` and `fstat` report about a file.
///
/// Swift does not let one module declare a type and a function with the same
/// name, so this module has the structure and not the function `stat(_:_:)`.
/// `lstat` and `fstat` are functions as usual.
public struct stat: Sendable {
    public var st_dev: dev_t
    public var st_mode: mode_t
    public var st_nlink: nlink_t
    public var st_ino: ino_t
    public var st_uid: uid_t
    public var st_gid: gid_t
    public var st_rdev: dev_t
    public var st_atimespec: timespec
    public var st_mtimespec: timespec
    public var st_ctimespec: timespec
    public var st_birthtimespec: timespec
    public var st_size: off_t
    public var st_blocks: blkcnt_t
    public var st_blksize: blksize_t
    public var st_flags: UInt32
    public var st_gen: UInt32

    public init() {
        self.init(
            st_dev: 0, st_mode: 0, st_nlink: 0, st_ino: 0, st_uid: 0, st_gid: 0, st_rdev: 0,
            st_atimespec: timespec(), st_mtimespec: timespec(), st_ctimespec: timespec(),
            st_birthtimespec: timespec(), st_size: 0, st_blocks: 0, st_blksize: 0, st_flags: 0, st_gen: 0)
    }

    public init(
        st_dev: dev_t, st_mode: mode_t, st_nlink: nlink_t, st_ino: ino_t, st_uid: uid_t, st_gid: gid_t,
        st_rdev: dev_t, st_atimespec: timespec, st_mtimespec: timespec, st_ctimespec: timespec,
        st_birthtimespec: timespec, st_size: off_t, st_blocks: blkcnt_t, st_blksize: blksize_t,
        st_flags: UInt32, st_gen: UInt32
    ) {
        self.st_dev = st_dev
        self.st_mode = st_mode
        self.st_nlink = st_nlink
        self.st_ino = st_ino
        self.st_uid = st_uid
        self.st_gid = st_gid
        self.st_rdev = st_rdev
        self.st_atimespec = st_atimespec
        self.st_mtimespec = st_mtimespec
        self.st_ctimespec = st_ctimespec
        self.st_birthtimespec = st_birthtimespec
        self.st_size = st_size
        self.st_blocks = st_blocks
        self.st_blksize = st_blksize
        self.st_flags = st_flags
        self.st_gen = st_gen
    }
}

/// One descriptor for `poll` to watch, with the events asked for and found.
public struct pollfd: Sendable, Hashable {
    public var fd: Int32
    public var events: Int16
    public var revents: Int16

    public init() {
        fd = 0
        events = 0
        revents = 0
    }

    public init(fd: Int32, events: Int16, revents: Int16) {
        self.fd = fd
        self.events = events
        self.revents = revents
    }
}
