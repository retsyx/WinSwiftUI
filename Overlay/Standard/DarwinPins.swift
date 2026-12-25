// Pins the names that both the Darwin shim and the Windows C runtime declare.
//
// An app file sees the C runtime's `close`, `read`, `stat`, `errno`, `ENOENT`
// and so on through `import Foundation`, and the shim's through
// `import Darwin`, so an unqualified use would be ambiguous. A declaration in
// the app's own module wins over both, and each one here forwards to the
// shim. Qualified uses such as `Darwin.close` never come through here.
//
// Only names that clash are pinned. The list was found by compiling a file
// that names every public declaration of the shim next to Foundation; when
// the shim gains a declaration the C runtime also has, add it here.
//
// `stat` is a structure and a function on a Mac. Swift cannot declare both in
// a module, so here both of its uses in an expression are functions: `stat()`
// makes an empty structure and `stat(path, &information)` asks. In a type
// (`var information: stat`) the name is ambiguous with the C runtime's, and
// `Darwin.stat` says which.

import Darwin

// MARK: Types

typealias timespec = Darwin.timespec
typealias off_t = Darwin.off_t
typealias ino_t = Darwin.ino_t
typealias dev_t = Darwin.dev_t

// MARK: Functions

@inline(__always)
func stat() -> Darwin.stat { Darwin.stat() }

@inline(__always) @discardableResult
func stat(_ path: UnsafePointer<CChar>!, _ buf: UnsafeMutablePointer<Darwin.stat>!) -> Int32 { Darwin._wsuStat(path, buf) }

@inline(__always) @discardableResult
func access(_ path: UnsafePointer<CChar>!, _ mode: Int32) -> Int32 { Darwin.access(path, mode) }

@inline(__always) @discardableResult
func chmod(_ path: UnsafePointer<CChar>!, _ mode: mode_t) -> Int32 { Darwin.chmod(path, mode) }

@_disfavoredOverload @inline(__always) @discardableResult
func chmod(_ path: UnsafePointer<CChar>!, _ mode: Int32) -> Int32 { Darwin.chmod(path, mode_t(truncatingIfNeeded: mode)) }

@inline(__always)
func getpid() -> Int32 { Darwin.getpid() }

@inline(__always)
func strdup(_ s1: UnsafePointer<CChar>!) -> UnsafeMutablePointer<CChar>! { Darwin.strdup(s1) }

@inline(__always) @discardableResult
func close(_ fd: Int32) -> Int32 { Darwin.close(fd) }

@inline(__always) @discardableResult
func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int) -> Int { Darwin.read(fd, buf, nbyte) }

@inline(__always) @discardableResult
func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: Int) -> Int { Darwin.write(fd, buf, nbyte) }

@inline(__always) @discardableResult
func open(_ path: UnsafePointer<CChar>, _ oflag: Int32) -> Int32 { Darwin.open(path, oflag) }

@inline(__always) @discardableResult
func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32 { Darwin.open(path, oflag, mode) }

// The C runtime declares `open`, `read` and `write` with other parameter
// types. A pin shadows only the declaration whose signature it repeats, so
// each of those signatures is pinned as well. They are disfavoured: a call
// that fits both, such as one with a literal argument, takes Darwin's form.

@_disfavoredOverload @inline(__always) @discardableResult
func open(_ path: UnsafePointer<CChar>, _ oflag: Int32, _ mode: Int32) -> Int32 {
    Darwin.open(path, oflag, mode_t(truncatingIfNeeded: mode))
}

@_disfavoredOverload @inline(__always) @discardableResult
func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: UInt32) -> Int32 {
    Int32(Darwin.read(fd, buf, Int(nbyte)))
}

@_disfavoredOverload @inline(__always) @discardableResult
func write(_ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: UInt32) -> Int32 {
    Int32(Darwin.write(fd, buf, Int(nbyte)))
}

@inline(__always) @discardableResult
func fstat(_ fd: Int32, _ buf: UnsafeMutablePointer<Darwin.stat>!) -> Int32 { Darwin.fstat(fd, buf) }

@inline(__always) @discardableResult
func rename(_ old: UnsafePointer<CChar>!, _ new: UnsafePointer<CChar>!) -> Int32 { Darwin.rename(old, new) }

@inline(__always) @discardableResult
func unlink(_ path: UnsafePointer<CChar>!) -> Int32 { Darwin.unlink(path) }

@inline(__always) @discardableResult
func rmdir(_ path: UnsafePointer<CChar>!) -> Int32 { Darwin.rmdir(path) }

@inline(__always) @discardableResult
func signal(_ sig: Int32, _ handler: sig_t!) -> sig_t! { Darwin.signal(sig, handler) }

@inline(__always)
func strerror(_ errnum: Int32) -> UnsafeMutablePointer<CChar>! { Darwin.strerror(errnum) }

// The working directory in a Mac app's form, `/C:/...` (Docs/path-form.md).
// The C runtime's `getcwd` takes an `int` size and gives `C:\...`.

@inline(__always) @discardableResult
func getcwd(_ buf: UnsafeMutablePointer<CChar>!, _ size: Int) -> UnsafeMutablePointer<CChar>! { Darwin.getcwd(buf, size) }

@_disfavoredOverload @inline(__always) @discardableResult
func getcwd(_ buf: UnsafeMutablePointer<CChar>!, _ size: Int32) -> UnsafeMutablePointer<CChar>! {
    Darwin.getcwd(buf, Int(size))
}

// MARK: errno and error numbers

var errno: Int32 {
    get { Darwin.errno }
    set { Darwin.errno = newValue }
}

let EPERM: Int32 = Darwin.EPERM
let ENOENT: Int32 = Darwin.ENOENT
let ESRCH: Int32 = Darwin.ESRCH
let EINTR: Int32 = Darwin.EINTR
let EIO: Int32 = Darwin.EIO
let ENXIO: Int32 = Darwin.ENXIO
let E2BIG: Int32 = Darwin.E2BIG
let ENOEXEC: Int32 = Darwin.ENOEXEC
let EBADF: Int32 = Darwin.EBADF
let ECHILD: Int32 = Darwin.ECHILD
let EAGAIN: Int32 = Darwin.EAGAIN
let ENOMEM: Int32 = Darwin.ENOMEM
let EACCES: Int32 = Darwin.EACCES
let EFAULT: Int32 = Darwin.EFAULT
let EBUSY: Int32 = Darwin.EBUSY
let EEXIST: Int32 = Darwin.EEXIST
let EXDEV: Int32 = Darwin.EXDEV
let ENODEV: Int32 = Darwin.ENODEV
let ENOTDIR: Int32 = Darwin.ENOTDIR
let EISDIR: Int32 = Darwin.EISDIR
let EINVAL: Int32 = Darwin.EINVAL
let ENFILE: Int32 = Darwin.ENFILE
let EMFILE: Int32 = Darwin.EMFILE
let ENOTTY: Int32 = Darwin.ENOTTY
let EFBIG: Int32 = Darwin.EFBIG
let ENOSPC: Int32 = Darwin.ENOSPC
let ESPIPE: Int32 = Darwin.ESPIPE
let EROFS: Int32 = Darwin.EROFS
let EMLINK: Int32 = Darwin.EMLINK
let EPIPE: Int32 = Darwin.EPIPE
let EDOM: Int32 = Darwin.EDOM
let ERANGE: Int32 = Darwin.ERANGE
let EDEADLK: Int32 = Darwin.EDEADLK
let ENAMETOOLONG: Int32 = Darwin.ENAMETOOLONG
let ENOLCK: Int32 = Darwin.ENOLCK
let ENOSYS: Int32 = Darwin.ENOSYS
let ENOTEMPTY: Int32 = Darwin.ENOTEMPTY
let EILSEQ: Int32 = Darwin.EILSEQ
let EADDRINUSE: Int32 = Darwin.EADDRINUSE
let EADDRNOTAVAIL: Int32 = Darwin.EADDRNOTAVAIL
let EAFNOSUPPORT: Int32 = Darwin.EAFNOSUPPORT
let EALREADY: Int32 = Darwin.EALREADY
let EBADMSG: Int32 = Darwin.EBADMSG
let ECANCELED: Int32 = Darwin.ECANCELED
let ECONNABORTED: Int32 = Darwin.ECONNABORTED
let ECONNREFUSED: Int32 = Darwin.ECONNREFUSED
let ECONNRESET: Int32 = Darwin.ECONNRESET
let EDESTADDRREQ: Int32 = Darwin.EDESTADDRREQ
let EHOSTUNREACH: Int32 = Darwin.EHOSTUNREACH
let EINPROGRESS: Int32 = Darwin.EINPROGRESS
let EISCONN: Int32 = Darwin.EISCONN
let ELOOP: Int32 = Darwin.ELOOP
let EMSGSIZE: Int32 = Darwin.EMSGSIZE
let ENETDOWN: Int32 = Darwin.ENETDOWN
let ENETRESET: Int32 = Darwin.ENETRESET
let ENETUNREACH: Int32 = Darwin.ENETUNREACH
let ENOBUFS: Int32 = Darwin.ENOBUFS
let ENOPROTOOPT: Int32 = Darwin.ENOPROTOOPT
let ENOTCONN: Int32 = Darwin.ENOTCONN
let ENOTSOCK: Int32 = Darwin.ENOTSOCK
let ENOTSUP: Int32 = Darwin.ENOTSUP
let EOPNOTSUPP: Int32 = Darwin.EOPNOTSUPP
let EOVERFLOW: Int32 = Darwin.EOVERFLOW
let EPROTO: Int32 = Darwin.EPROTO
let EPROTONOSUPPORT: Int32 = Darwin.EPROTONOSUPPORT
let EPROTOTYPE: Int32 = Darwin.EPROTOTYPE
let ETIMEDOUT: Int32 = Darwin.ETIMEDOUT
let ETXTBSY: Int32 = Darwin.ETXTBSY
let EWOULDBLOCK: Int32 = Darwin.EWOULDBLOCK

// MARK: open(2) flags and file modes

let O_RDONLY: Int32 = Darwin.O_RDONLY
let O_WRONLY: Int32 = Darwin.O_WRONLY
let O_RDWR: Int32 = Darwin.O_RDWR
let O_APPEND: Int32 = Darwin.O_APPEND
let O_CREAT: Int32 = Darwin.O_CREAT
let O_TRUNC: Int32 = Darwin.O_TRUNC
let O_EXCL: Int32 = Darwin.O_EXCL
let S_IFMT: mode_t = Darwin.S_IFMT
let S_IFIFO: mode_t = Darwin.S_IFIFO
let S_IFCHR: mode_t = Darwin.S_IFCHR
let S_IFDIR: mode_t = Darwin.S_IFDIR
let S_IFREG: mode_t = Darwin.S_IFREG

// MARK: Signals

let SIGINT: Int32 = Darwin.SIGINT
let SIGILL: Int32 = Darwin.SIGILL
let SIGABRT: Int32 = Darwin.SIGABRT
let SIGFPE: Int32 = Darwin.SIGFPE
let SIGSEGV: Int32 = Darwin.SIGSEGV
let SIGTERM: Int32 = Darwin.SIGTERM
var SIG_DFL: sig_t? { Darwin.SIG_DFL }
var SIG_IGN: sig_t { Darwin.SIG_IGN }
var SIG_ERR: sig_t { Darwin.SIG_ERR }
