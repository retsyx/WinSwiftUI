import ShimSupport

// `FileHandle.fileDescriptor`.
//
// Windows Foundation marks the property unavailable: its file handle wraps a
// Win32 handle and owns no C runtime descriptor. The standard overlay pins the
// property inside app modules and forwards here.
//
// The body is phase 2.2, because it settles who owns what:
// - A handle Foundation made (`Pipe`, `FileHandle(forReadingFrom:)`) has no
//   descriptor. `_open_osfhandle` on its Win32 handle makes one that also
//   owns the handle, so closing either side leaves the other dangling, and
//   duplicating the handle first keeps a pipe open after the file handle
//   closes it, which hides end-of-file from the reader.
// - A handle made by `FileHandle(fileDescriptor:closeOnDealloc: true)` closes
//   the Win32 handle and never the descriptor, which leaks a slot of the C
//   runtime's descriptor table each time.
// Both point at a descriptor table of the shim's own in WSUDarwin, in which a
// descriptor borrowed from a file handle owns nothing.

/// The descriptor of a file handle. Not Apple API: the standard overlay
/// forwards the app's `FileHandle.fileDescriptor` here.
public func _wsuFileDescriptor(of fileHandle: FileHandle) -> Int32 {
    unimplemented("FileHandle.fileDescriptor")
}
