import Foundation

// Darwin's names for the socket errors that Windows' `POSIXErrorCode` lacks.
//
// The type is the C runtime's enumeration, which stops at the classic codes,
// and no code can be added to it. An `NWError` reports each of these errors as
// the nearest classic code, and here each name is that code: an app that
// checks for `.posix(.ECONNREFUSED)`, or makes `.posix(.ECANCELED)`, means the
// same error as this module. Two names can be one code: `.ECANCELED` is
// `.EINTR`, and `.ECONNRESET` and `.ENOTCONN` are both `.EPIPE`.

extension POSIXErrorCode {
    /// The operation was cancelled.
    public static var ECANCELED: POSIXErrorCode { NWError.PosixName.ECANCELED.code }
    /// The address is in use.
    public static var EADDRINUSE: POSIXErrorCode { NWError.PosixName.EADDRINUSE.code }
    /// The address is not to be had.
    public static var EADDRNOTAVAIL: POSIXErrorCode { NWError.PosixName.EADDRNOTAVAIL.code }
    /// Nobody listens at the address.
    public static var ECONNREFUSED: POSIXErrorCode { NWError.PosixName.ECONNREFUSED.code }
    /// The peer reset the connection.
    public static var ECONNRESET: POSIXErrorCode { NWError.PosixName.ECONNRESET.code }
    /// The connection was given up.
    public static var ECONNABORTED: POSIXErrorCode { NWError.PosixName.ECONNABORTED.code }
    /// The socket is not connected.
    public static var ENOTCONN: POSIXErrorCode { NWError.PosixName.ENOTCONN.code }
    /// The network is down.
    public static var ENETDOWN: POSIXErrorCode { NWError.PosixName.ENETDOWN.code }
    /// The network cannot be reached.
    public static var ENETUNREACH: POSIXErrorCode { NWError.PosixName.ENETUNREACH.code }
    /// The host is down.
    public static var EHOSTDOWN: POSIXErrorCode { NWError.PosixName.EHOSTDOWN.code }
    /// The host cannot be reached.
    public static var EHOSTUNREACH: POSIXErrorCode { NWError.PosixName.EHOSTUNREACH.code }
    /// The operation timed out.
    public static var ETIMEDOUT: POSIXErrorCode { NWError.PosixName.ETIMEDOUT.code }
}
