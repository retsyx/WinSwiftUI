import WinSDK

// The native API (`ntdll`), which this module needs for three things Win32
// cannot do: opening a name relative to an open directory, renaming without
// replacing as one atomic step, and removing a file the POSIX way.
//
// `winternl.h` declares these functions, but the SDK's module map names no
// import library for them, so a direct call does not link. Naming `ntdll.lib`
// would take a linker setting in every package that uses this module. They
// are looked up at run time instead: `ntdll.dll` is loaded in every process.

internal enum Native {
    typealias CreateFile = @convention(c) (
        UnsafeMutablePointer<HANDLE?>, DWORD, UnsafeMutablePointer<OBJECT_ATTRIBUTES>, UnsafeMutablePointer<IO_STATUS_BLOCK>,
        UnsafeMutablePointer<LARGE_INTEGER>?, ULONG, ULONG, ULONG, ULONG, UnsafeMutableRawPointer?, ULONG) -> NTSTATUS
    typealias FileInformation = @convention(c) (
        HANDLE, UnsafeMutablePointer<IO_STATUS_BLOCK>, UnsafeMutableRawPointer, ULONG, Int32) -> NTSTATUS
    typealias ObjectInformation = @convention(c) (
        HANDLE, Int32, UnsafeMutableRawPointer, ULONG, UnsafeMutablePointer<ULONG>?) -> NTSTATUS
    typealias StatusToError = @convention(c) (NTSTATUS) -> ULONG
    typealias CreateNamedPipeFile = @convention(c) (
        UnsafeMutablePointer<HANDLE?>, DWORD, UnsafeMutablePointer<OBJECT_ATTRIBUTES>, UnsafeMutablePointer<IO_STATUS_BLOCK>,
        ULONG, ULONG, ULONG, ULONG, ULONG, ULONG, ULONG, ULONG, ULONG, UnsafeMutablePointer<LARGE_INTEGER>?) -> NTSTATUS

    static let createFile: CreateFile = function("NtCreateFile")
    static let setInformationFile: FileInformation = function("NtSetInformationFile")
    static let queryInformationFile: FileInformation = function("NtQueryInformationFile")
    static let queryObject: ObjectInformation = function("NtQueryObject")
    static let statusToError: StatusToError = function("RtlNtStatusToDosError")
    static let createNamedPipeFile: CreateNamedPipeFile = function("NtCreateNamedPipeFile")

    private static func function<Function>(_ name: String) -> Function {
        let library = "ntdll.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) }
        guard let address = GetProcAddress(library, name) else { fatalError("ntdll.dll has no \(name)") }
        return unsafeBitCast(address, to: Function.self)
    }

    // Values of FILE_INFORMATION_CLASS that `winternl.h` leaves out.
    static let fileRenameInformation: Int32 = 10
    static let fileDispositionInformation: Int32 = 13
    static let filePipeLocalInformation: Int32 = 24
    static let fileAccessInformation: Int32 = 8
    static let fileHardLinkInformation: Int32 = 46
    static let fileDispositionInformationEx: Int32 = 64
    static let fileRenameInformationEx: Int32 = 65

    // Flags of the two extended classes.
    static let renameReplaceIfExists: ULONG = 0x1
    static let renamePOSIXSemantics: ULONG = 0x2
    static let renameIgnoreReadOnly: ULONG = 0x40
    static let dispositionDelete: ULONG = 0x1
    static let dispositionPOSIXSemantics: ULONG = 0x2
    static let dispositionIgnoreReadOnly: ULONG = 0x10

    // What the status block's `Information` says after a create.
    static let fileCreated: UInt = 2

    // Status codes this module tells apart.
    static let fileIsADirectory = NTSTATUS(bitPattern: 0xC000_00BA)
    static let invalidInfoClass = NTSTATUS(bitPattern: 0xC000_0003)
    static let invalidParameter = NTSTATUS(bitPattern: 0xC000_000D)
    static let notSupported = NTSTATUS(bitPattern: 0xC000_00BB)
    static let notImplemented = NTSTATUS(bitPattern: 0xC000_0002)
    static let objectNameCollision = NTSTATUS(bitPattern: 0xC000_0035)
    static let accessDenied = NTSTATUS(bitPattern: 0xC000_0022)
    static let sharingViolation = NTSTATUS(bitPattern: 0xC000_0043)
    static let deletePending = NTSTATUS(bitPattern: 0xC000_0056)
    static let cannotDelete = NTSTATUS(bitPattern: 0xC000_0121)

    /// Whether a status means the file system does not know an information
    /// class or its flags, so the older class should be tried.
    static func isUnsupported(_ status: NTSTATUS) -> Bool {
        status == invalidInfoClass || status == invalidParameter || status == notSupported || status == notImplemented
    }

    /// The error number for a status code.
    static func errorNumber(_ status: NTSTATUS) -> Int32 {
        // Win32 folds this one into "access denied".
        if status == fileIsADirectory { return EISDIR }
        return WSUDarwin.errorNumber(forWindowsError: statusToError(status))
    }

    /// Sets `errno` from a status code and returns -1.
    static func fail(_ status: NTSTATUS) -> Int32 {
        errno = errorNumber(status)
        return -1
    }

    /// What `open(relativeTo:...)` returns.
    struct Opened {
        var handle: HANDLE
        var created: Bool
    }

    /// Opens or creates `name` below the directory `root`.
    ///
    /// The system resolves the name starting from the directory the handle
    /// refers to, wherever that directory now is in the tree. Renaming or
    /// replacing one of its ancestors cannot send the lookup somewhere else,
    /// which a path put together from strings cannot promise. An empty name
    /// opens the directory itself again.
    ///
    /// `name` uses backslashes and has no `.` or `..` components. The handle
    /// is not inheritable.
    ///
    /// The handle is given the rights to wait on it and to read the file's
    /// attributes as well as `access`, as Win32 gives every handle it opens.
    /// With `exactAccess` it gets `access` and nothing more, for looking at a
    /// file whose access control list grants its owner next to nothing; such
    /// a handle is good for queries and not for reading or writing.
    static func open(
        relativeTo root: HANDLE, name: String, access: DWORD, attributes: DWORD = DWORD(FILE_ATTRIBUTE_NORMAL),
        disposition: Int32, options: Int32, security: UnsafeMutableRawPointer? = nil, exactAccess: Bool = false
    ) -> Result<Opened, NativeFailure> {
        var units = Array(name.utf16)
        guard units.count < 32_767 else { return .failure(NativeFailure(errorNumber: ENAMETOOLONG)) }
        return units.withUnsafeMutableBufferPointer { buffer -> Result<Opened, NativeFailure> in
            var objectName = UNICODE_STRING(
                Length: USHORT(buffer.count * 2), MaximumLength: USHORT(buffer.count * 2), Buffer: buffer.baseAddress)
            return withUnsafeMutablePointer(to: &objectName) { objectName in
                var object = OBJECT_ATTRIBUTES(
                    Length: ULONG(MemoryLayout<OBJECT_ATTRIBUTES>.size), RootDirectory: root, ObjectName: objectName,
                    Attributes: ULONG(OBJ_CASE_INSENSITIVE), SecurityDescriptor: security, SecurityQualityOfService: nil)
                var block = IO_STATUS_BLOCK()
                var handle: HANDLE?
                let wanted = exactAccess ? access : access | DWORD(SYNCHRONIZE) | DWORD(FILE_READ_ATTRIBUTES)
                let status = createFile(
                    &handle, wanted, &object, &block, nil, attributes,
                    ULONG(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), ULONG(disposition), ULONG(options), nil, 0)
                guard status >= 0, let handle else { return .failure(NativeFailure(errorNumber: errorNumber(status), status: status)) }
                return .success(Opened(handle: handle, created: block.Information == fileCreated))
            }
        }
    }

    /// Creates the server end of a new named pipe that this process writes
    /// and its client reads, in no-wait mode, with room for `capacity` bytes.
    ///
    /// This is what `CreateNamedPipeW` does for an outbound pipe, with one
    /// difference that is the reason for not calling it: the handle may also
    /// read the pipe's attributes. Win32 gives the writing end of an outbound
    /// pipe no such right, and without it the pipe cannot be asked how much
    /// room it has or whether its reader has gone, which `poll` and a
    /// non-blocking `write` need to know.
    ///
    /// The pipe has one instance, takes local clients only, and fails with
    /// "already exists" if anything has `name` already, so nobody can have
    /// put a pipe of their own in its place. `name` is the part after
    /// `\\.\pipe\`.
    static func createOutboundPipe(
        name: String, capacity: ULONG, security: UnsafeMutableRawPointer?
    ) -> Result<HANDLE, NativeFailure> {
        var units = Array((#"\??\pipe\"# + name).utf16)
        return units.withUnsafeMutableBufferPointer { buffer -> Result<HANDLE, NativeFailure> in
            var objectName = UNICODE_STRING(
                Length: USHORT(buffer.count * 2), MaximumLength: USHORT(buffer.count * 2), Buffer: buffer.baseAddress)
            return withUnsafeMutablePointer(to: &objectName) { objectName in
                var object = OBJECT_ATTRIBUTES(
                    Length: ULONG(MemoryLayout<OBJECT_ATTRIBUTES>.size), RootDirectory: nil, ObjectName: objectName,
                    Attributes: ULONG(OBJ_CASE_INSENSITIVE), SecurityDescriptor: security, SecurityQualityOfService: nil)
                var block = IO_STATUS_BLOCK()
                var handle: HANDLE?
                // How long a client's WaitNamedPipe waits by default: 50 ms, as Win32 sets it.
                var timeout = LARGE_INTEGER()
                timeout.QuadPart = -500_000
                let byteStream: ULONG = 0, rejectRemoteClients: ULONG = 0x2, noWait: ULONG = 1
                // `WRITE_DAC` is for `_wsuWithPipe(forFIFO:)`: a launcher adds a
                // sandboxed reader's identity to the pipe's list through it.
                let status = createNamedPipeFile(
                    &handle, DWORD(GENERIC_WRITE) | DWORD(FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE) | DWORD(WRITE_DAC),
                    &object, &block,
                    ULONG(FILE_SHARE_READ), ULONG(FILE_CREATE), ULONG(FILE_SYNCHRONOUS_IO_NONALERT),
                    byteStream | rejectRemoteClients, byteStream, noWait, 1, 0, capacity, &timeout)
                guard status >= 0, let handle else { return .failure(NativeFailure(errorNumber: errorNumber(status))) }
                return .success(handle)
            }
        }
    }

    /// Options for a handle used for one blocking call at a time, as every
    /// handle behind a descriptor is.
    static let synchronous = FILE_SYNCHRONOUS_IO_NONALERT | FILE_OPEN_FOR_BACKUP_INTENT

    /// Sets a file's information from a fixed-size structure of plain values.
    static func setInformation<Information>(_ handle: HANDLE, _ kind: Int32, _ information: Information) -> NTSTATUS {
        var information = information
        var block = IO_STATUS_BLOCK()
        return withUnsafeMutableBytes(of: &information) {
            setInformationFile(handle, &block, $0.baseAddress!, ULONG($0.count), kind)
        }
    }

    /// Reads a file's information into a fixed-size structure.
    static func queryInformation<Information>(_ handle: HANDLE, _ kind: Int32, into information: inout Information) -> NTSTATUS {
        var block = IO_STATUS_BLOCK()
        return withUnsafeMutableBytes(of: &information) {
            queryInformationFile(handle, &block, $0.baseAddress!, ULONG($0.count), kind)
        }
    }
}

/// Why a native call failed, as an error number, and the status the system
/// gave where there was one (0 where the failure was found before the call).
internal struct NativeFailure: Error {
    var errorNumber: Int32
    var status: NTSTATUS = 0
}

/// What the pipe file system reports about one end of a pipe.
internal struct PipeLocalInformation {
    var namedPipeType: ULONG = 0
    var namedPipeConfiguration: ULONG = 0
    var maximumInstances: ULONG = 0
    var currentInstances: ULONG = 0
    var inboundQuota: ULONG = 0
    var readDataAvailable: ULONG = 0
    var outboundQuota: ULONG = 0
    var writeQuotaAvailable: ULONG = 0
    var namedPipeState: ULONG = 0
    var namedPipeEnd: ULONG = 0

    /// The other end has been closed.
    static let closingState: ULONG = 4

    /// Information about the pipe end `handle`, or nil if it cannot be read.
    static func read(_ handle: HANDLE) -> PipeLocalInformation? {
        var information = PipeLocalInformation()
        return Native.queryInformation(handle, Native.filePipeLocalInformation, into: &information) >= 0 ? information : nil
    }
}
