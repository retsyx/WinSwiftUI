import CRT

// Constants of the POSIX and Darwin C API.
//
// Flag values are Darwin's, since only this module interprets them. The two
// exceptions are the `E...` error numbers and the signals the C runtime
// knows, which take the C runtime's values because `errno` and `signal` are
// shared with it (see Darwin.swift).

// MARK: open(2) flags

public let O_RDONLY: Int32 = 0x0000
public let O_WRONLY: Int32 = 0x0001
public let O_RDWR: Int32 = 0x0002
public let O_ACCMODE: Int32 = 0x0003
public let O_NONBLOCK: Int32 = 0x0004
public let O_APPEND: Int32 = 0x0008
public let O_SHLOCK: Int32 = 0x0010
public let O_EXLOCK: Int32 = 0x0020
public let O_NOFOLLOW: Int32 = 0x0100
public let O_CREAT: Int32 = 0x0200
public let O_TRUNC: Int32 = 0x0400
public let O_EXCL: Int32 = 0x0800
/// The descriptor is wanted only for event notification, as a file-system
/// dispatch source uses it.
public let O_EVTONLY: Int32 = 0x8000
public let O_NOCTTY: Int32 = 0x20000
public let O_DIRECTORY: Int32 = 0x100000
public let O_SYMLINK: Int32 = 0x200000
public let O_CLOEXEC: Int32 = 0x1000000

// MARK: File modes

public let S_IFMT: mode_t = 0o170000
public let S_IFIFO: mode_t = 0o010000
public let S_IFCHR: mode_t = 0o020000
public let S_IFDIR: mode_t = 0o040000
public let S_IFBLK: mode_t = 0o060000
public let S_IFREG: mode_t = 0o100000
public let S_IFLNK: mode_t = 0o120000
public let S_IFSOCK: mode_t = 0o140000

public let S_IRWXU: mode_t = 0o700
public let S_IRUSR: mode_t = 0o400
public let S_IWUSR: mode_t = 0o200
public let S_IXUSR: mode_t = 0o100
public let S_IRWXG: mode_t = 0o070
public let S_IRGRP: mode_t = 0o040
public let S_IWGRP: mode_t = 0o020
public let S_IXGRP: mode_t = 0o010
public let S_IRWXO: mode_t = 0o007
public let S_IROTH: mode_t = 0o004
public let S_IWOTH: mode_t = 0o002
public let S_IXOTH: mode_t = 0o001

// MARK: fcntl(2)

public let F_DUPFD: Int32 = 0
public let F_GETFD: Int32 = 1
public let F_SETFD: Int32 = 2
public let F_GETFL: Int32 = 3
public let F_SETFL: Int32 = 4
public let F_GETPATH: Int32 = 50
public let F_FULLFSYNC: Int32 = 51
public let F_DUPFD_CLOEXEC: Int32 = 67
public let F_SETNOSIGPIPE: Int32 = 73
public let F_GETNOSIGPIPE: Int32 = 74
public let FD_CLOEXEC: Int32 = 1

// MARK: flock(2)

public let LOCK_SH: Int32 = 1
public let LOCK_EX: Int32 = 2
public let LOCK_NB: Int32 = 4
public let LOCK_UN: Int32 = 8

// MARK: poll(2)

public let POLLIN: Int32 = 0x0001
public let POLLPRI: Int32 = 0x0002
public let POLLOUT: Int32 = 0x0004
public let POLLERR: Int32 = 0x0008
public let POLLHUP: Int32 = 0x0010
public let POLLNVAL: Int32 = 0x0020
public let POLLRDNORM: Int32 = 0x0040
public let POLLWRNORM: Int32 = 0x0004
public let POLLRDBAND: Int32 = 0x0080
public let POLLWRBAND: Int32 = 0x0100

// MARK: access(2)

/// Whether the item exists.
public let F_OK: Int32 = 0
/// Whether it may be run, or searched if it is a directory.
public let X_OK: Int32 = 1
/// Whether it may be written.
public let W_OK: Int32 = 2
/// Whether it may be read.
public let R_OK: Int32 = 4

// MARK: Directory-relative calls

/// Stands for the current working directory where a directory descriptor is expected.
public let AT_FDCWD: Int32 = -2
public let AT_EACCESS: Int32 = 0x0010
public let AT_SYMLINK_NOFOLLOW: Int32 = 0x0020
public let AT_SYMLINK_FOLLOW: Int32 = 0x0040
public let AT_REMOVEDIR: Int32 = 0x0080

// MARK: renamex_np, copyfile, extended attributes

public let RENAME_SWAP: Int32 = 0x0000_0002
public let RENAME_EXCL: Int32 = 0x0000_0004

public let COPYFILE_ACL: Int32 = 1 << 0
public let COPYFILE_STAT: Int32 = 1 << 1
public let COPYFILE_XATTR: Int32 = 1 << 2
public let COPYFILE_DATA: Int32 = 1 << 3
public let COPYFILE_SECURITY: Int32 = COPYFILE_STAT | COPYFILE_ACL
public let COPYFILE_METADATA: Int32 = COPYFILE_SECURITY | COPYFILE_XATTR
public let COPYFILE_ALL: Int32 = COPYFILE_METADATA | COPYFILE_DATA
public let COPYFILE_RECURSIVE: Int32 = 1 << 15
public let COPYFILE_EXCL: Int32 = 1 << 17
public let COPYFILE_NOFOLLOW_SRC: Int32 = 1 << 18
public let COPYFILE_NOFOLLOW_DST: Int32 = 1 << 19
public let COPYFILE_MOVE: Int32 = 1 << 20
public let COPYFILE_UNLINK: Int32 = 1 << 21
public let COPYFILE_NOFOLLOW: Int32 = COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST
/// Copy by cloning where the file system can, falling back to a real copy.
public let COPYFILE_CLONE: Int32 = 1 << 24
public let COPYFILE_CLONE_FORCE: Int32 = 1 << 25

public let XATTR_NOFOLLOW: Int32 = 0x0001
public let XATTR_CREATE: Int32 = 0x0002
public let XATTR_REPLACE: Int32 = 0x0004

// MARK: Limits

/// The length Darwin guarantees for a path buffer, in bytes.
public let PATH_MAX: Int32 = 1024
/// The largest write to a pipe that is guaranteed to be atomic.
public let PIPE_BUF: Int32 = 512

// MARK: Signals

public let SIGHUP: Int32 = 1
public let SIGINT: Int32 = CRT.SIGINT
public let SIGQUIT: Int32 = 3
public let SIGILL: Int32 = CRT.SIGILL
public let SIGTRAP: Int32 = 5
public let SIGABRT: Int32 = CRT.SIGABRT
public let SIGFPE: Int32 = CRT.SIGFPE
public let SIGKILL: Int32 = 9
public let SIGBUS: Int32 = 10
public let SIGSEGV: Int32 = CRT.SIGSEGV
public let SIGSYS: Int32 = 12
public let SIGPIPE: Int32 = 13
public let SIGALRM: Int32 = 14
public let SIGTERM: Int32 = CRT.SIGTERM
public let SIGSTOP: Int32 = 17
public let SIGCONT: Int32 = 19
public let SIGUSR1: Int32 = 30
public let SIGUSR2: Int32 = 31

/// The default action for a signal.
public var SIG_DFL: sig_t? { nil }
/// Ignore the signal.
public var SIG_IGN: sig_t { unsafeBitCast(1, to: sig_t.self) }
/// What `signal` returns when it fails.
public var SIG_ERR: sig_t { unsafeBitCast(-1, to: sig_t.self) }

// MARK: Error numbers

public let EPERM: Int32 = CRT.EPERM
public let ENOENT: Int32 = CRT.ENOENT
public let ESRCH: Int32 = CRT.ESRCH
public let EINTR: Int32 = CRT.EINTR
public let EIO: Int32 = CRT.EIO
public let ENXIO: Int32 = CRT.ENXIO
public let E2BIG: Int32 = CRT.E2BIG
public let ENOEXEC: Int32 = CRT.ENOEXEC
public let EBADF: Int32 = CRT.EBADF
public let ECHILD: Int32 = CRT.ECHILD
public let EAGAIN: Int32 = CRT.EAGAIN
public let ENOMEM: Int32 = CRT.ENOMEM
public let EACCES: Int32 = CRT.EACCES
public let EFAULT: Int32 = CRT.EFAULT
public let EBUSY: Int32 = CRT.EBUSY
public let EEXIST: Int32 = CRT.EEXIST
public let EXDEV: Int32 = CRT.EXDEV
public let ENODEV: Int32 = CRT.ENODEV
public let ENOTDIR: Int32 = CRT.ENOTDIR
public let EISDIR: Int32 = CRT.EISDIR
public let EINVAL: Int32 = CRT.EINVAL
public let ENFILE: Int32 = CRT.ENFILE
public let EMFILE: Int32 = CRT.EMFILE
public let ENOTTY: Int32 = CRT.ENOTTY
public let EFBIG: Int32 = CRT.EFBIG
public let ENOSPC: Int32 = CRT.ENOSPC
public let ESPIPE: Int32 = CRT.ESPIPE
public let EROFS: Int32 = CRT.EROFS
public let EMLINK: Int32 = CRT.EMLINK
public let EPIPE: Int32 = CRT.EPIPE
public let EDOM: Int32 = CRT.EDOM
public let ERANGE: Int32 = CRT.ERANGE
public let EDEADLK: Int32 = CRT.EDEADLK
public let ENAMETOOLONG: Int32 = CRT.ENAMETOOLONG
public let ENOLCK: Int32 = CRT.ENOLCK
public let ENOSYS: Int32 = CRT.ENOSYS
public let ENOTEMPTY: Int32 = CRT.ENOTEMPTY
public let EILSEQ: Int32 = CRT.EILSEQ
public let EADDRINUSE: Int32 = CRT.EADDRINUSE
public let EADDRNOTAVAIL: Int32 = CRT.EADDRNOTAVAIL
public let EAFNOSUPPORT: Int32 = CRT.EAFNOSUPPORT
public let EALREADY: Int32 = CRT.EALREADY
public let EBADMSG: Int32 = CRT.EBADMSG
public let ECANCELED: Int32 = CRT.ECANCELED
public let ECONNABORTED: Int32 = CRT.ECONNABORTED
public let ECONNREFUSED: Int32 = CRT.ECONNREFUSED
public let ECONNRESET: Int32 = CRT.ECONNRESET
public let EDESTADDRREQ: Int32 = CRT.EDESTADDRREQ
public let EHOSTUNREACH: Int32 = CRT.EHOSTUNREACH
public let EINPROGRESS: Int32 = CRT.EINPROGRESS
public let EISCONN: Int32 = CRT.EISCONN
public let ELOOP: Int32 = CRT.ELOOP
public let EMSGSIZE: Int32 = CRT.EMSGSIZE
public let ENETDOWN: Int32 = CRT.ENETDOWN
public let ENETRESET: Int32 = CRT.ENETRESET
public let ENETUNREACH: Int32 = CRT.ENETUNREACH
public let ENOBUFS: Int32 = CRT.ENOBUFS
public let ENOPROTOOPT: Int32 = CRT.ENOPROTOOPT
public let ENOTCONN: Int32 = CRT.ENOTCONN
public let ENOTSOCK: Int32 = CRT.ENOTSOCK
public let ENOTSUP: Int32 = CRT.ENOTSUP
public let EOPNOTSUPP: Int32 = CRT.EOPNOTSUPP
public let EOVERFLOW: Int32 = CRT.EOVERFLOW
public let EPROTO: Int32 = CRT.EPROTO
public let EPROTONOSUPPORT: Int32 = CRT.EPROTONOSUPPORT
public let EPROTOTYPE: Int32 = CRT.EPROTOTYPE
public let ETIMEDOUT: Int32 = CRT.ETIMEDOUT
public let ETXTBSY: Int32 = CRT.ETXTBSY
/// The same error as `EAGAIN`, as on Darwin. The C runtime has two numbers.
public let EWOULDBLOCK: Int32 = CRT.EAGAIN
/// The named extended attribute does not exist. The C runtime has no such
/// error, so this takes Darwin's number, which the C runtime does not use.
public let ENOATTR: Int32 = 93
// Likewise the three below.
/// The host is down.
public let EHOSTDOWN: Int32 = 64
/// The user's quota on the volume is used up.
public let EDQUOT: Int32 = 69
/// The file that was open is no longer there: its volume has changed under it.
public let ESTALE: Int32 = 70
