# File descriptors and the POSIX layer: design

This is the design for the working `WSUDarwin` layer (PLAN.md work package 2.2). It replaces one decision made in phase 1 and settles the security-relevant questions that work package 1.5A raised (`Docs/reports/1.5A-system.md`, decisions 4 to 6).

## Decision reversed: descriptors are the shim's own

Phase 1 made a descriptor a C runtime descriptor. That cannot be made correct:

- Windows Foundation has no `FileHandle.fileDescriptor`. Giving a Foundation handle a C runtime descriptor creates two owners of one Win32 handle; duplicating the handle first keeps a pipe open after the file handle closes it, which hides end-of-file from the other end.
- Foundation's `FileHandle(fileDescriptor:closeOnDealloc: true)` closes the Win32 handle and never the descriptor, leaking a C runtime descriptor slot each time. LAD does this for every file it reads that way.

So `WSUDarwin` keeps its own descriptor table, and no function in it touches the C runtime's.

## The table

A descriptor is a small non-negative integer naming an entry:

| Field | Meaning |
| --- | --- |
| handle | The Win32 handle |
| kind | Regular file, directory, pipe, FIFO server, character device |
| access | Read, write or both |
| status flags | `O_NONBLOCK`, `O_APPEND` |
| descriptor flags | `FD_CLOEXEC` |
| ownership | Owned by the table, or borrowed from a `FileHandle` (held weakly) |

Rules:

- Descriptors 0, 1 and 2 are borrowed entries over the standard handles.
- A new descriptor is the lowest free number at or above the requested minimum, as POSIX requires.
- `close` on an owned entry closes the handle. On a borrowed entry it only removes the entry.
- A borrowed entry whose `FileHandle` has gone is dead: every operation on it fails with `EBADF`, and the number may be reused.
- The table is safe to use from any thread.
- Every handle the layer creates is non-inheritable. `FD_CLOEXEC` is recorded and reported, but nothing is inherited either way; child processes get exactly the handles `Process` passes.

### Working with Foundation

Three members are pinned in the standard overlay and forward to functions in FoundationCompat:

- `FileHandle.fileDescriptor`: returns the descriptor of a borrowed entry for the handle, creating the entry on first use and remembering the `FileHandle` weakly. Asking again returns the same number.
- `FileHandle(fileDescriptor:closeOnDealloc:)` and `FileHandle(fileDescriptor:)`: make a Foundation handle over the entry's Win32 handle. With `closeOnDealloc: true` the entry becomes borrowed from the new `FileHandle`, which now owns the Win32 handle; with `false` the table stays the owner.

Inside shim modules the pins do not apply, so shim code calls those functions directly.

## Function by function

Errors are reported the POSIX way: return -1 and set `errno`, mapped from the Win32 error.

**`open`, `openat`.** `CreateFileW` for an absolute path; for a path relative to a directory descriptor, `NtCreateFile` with that directory's handle as the root, so that the lookup really is relative to the open directory and cannot be redirected by renaming or replacing an ancestor. LAD uses `openat` with `O_NOFOLLOW` precisely as a defence against that.

- Sharing: read, write and delete, so that an open file can be renamed or removed, as on POSIX.
- `O_CREAT`, `O_EXCL`, `O_TRUNC` map to the creation disposition.
- `O_DIRECTORY`: open with backup semantics and fail with `ENOTDIR` if it is not a directory.
- `O_NOFOLLOW`: open the reparse point itself, and fail with `ELOOP` if the final component is a symbolic link or junction.
- `O_APPEND`: every write goes to the end of the file.
- `O_EVTONLY`: open for attribute access only.
- The mode argument: see "Ownership and permissions".

**`read`, `write`, `pread`.** `ReadFile` and `WriteFile`. On a pipe with `O_NONBLOCK`, a read with nothing available fails with `EAGAIN`, and a write that cannot proceed fails with `EAGAIN`. A read from a pipe whose writer has gone returns 0. A write to a pipe whose reader has gone fails with `EPIPE`; there is no `SIGPIPE`, so `F_SETNOSIGPIPE` succeeds and does nothing.

**`fstat`, `lstat`.** From the handle's information: size, times, link count, file index as `st_ino`, volume serial number as `st_dev`, and the type bits, including `S_IFLNK` for a link under `lstat` and `S_IFIFO` for pipes. Owner and permission bits: see below.

**`fcntl`.** `F_GETFL` and `F_SETFL` (`O_NONBLOCK`, `O_APPEND`), `F_GETFD` and `F_SETFD`, `F_DUPFD` and `F_DUPFD_CLOEXEC` (a duplicated handle in a new owned entry at or above the argument), `F_SETNOSIGPIPE`, `F_FULLFSYNC`. Anything else fails with `EINVAL`.

**`poll`.** A pipe is readable when it has bytes or its writer has gone (`POLLHUP`). A regular file is always ready. Anonymous pipes cannot be waited on, so a timeout is honoured by re-checking at a short interval; say what interval and why in the code.

**`flock`.** A byte-range lock at a fixed offset far beyond any real data, so that the lock is advisory, as on POSIX: it excludes other lockers and never blocks ordinary reads and writes. `LOCK_NB` fails with `EWOULDBLOCK`. Converting between shared and exclusive is unlock then lock, which is not atomic; say so in the code. The exported C symbol `flock` must use the same table.

**`rename`, `renameat`, `renamex_np`.** Rename by handle with POSIX semantics, replacing the destination atomically. `RENAME_EXCL` renames without replacing and fails with `EEXIST`; this must be atomic, because LAD relies on it to publish a design without overwriting another. `RENAME_SWAP` has no atomic equivalent on Windows: do it as three renames through a temporary name, undo the steps already done if one fails, and say in the code that a crash between steps can leave the temporary name behind.

**`unlinkat`, `mkdirat`.** Relative to the directory handle, as `openat` is. `AT_REMOVEDIR` removes a directory.

**`copyfile`.** Implement what LAD's five call sites use; read them. `COPYFILE_CLONE` implies not replacing an existing destination. Where the volume supports block cloning the system does it; elsewhere it is an ordinary copy.

**`getxattr`.** Windows has no extended attributes, and LAD asks only for Finder information. Fail with `ENOATTR`.

**`kill`.** Signal 0 tests whether the process exists. `SIGKILL` and `SIGTERM` terminate it. Other signals fail with `EINVAL`. A process ID is the Windows process ID, which is what Foundation's `Process` reports. Process groups (negative IDs) are not supported.

**`mkfifo`.** See the last section.

**File-system dispatch source.** `DispatchSource.makeFileSystemObjectSource` on a directory descriptor delivers `.write` when the directory's contents change, using the system's directory change notifications. Cancelling the source stops the watch and runs the cancel handler.

## Ownership and permissions

This part is security-relevant. LAD checks that its build folder is private with `st_uid == getuid() && (st_mode & 0o777) == 0o700`, and creates private files with mode `0o600`. A layer that always answers "private" turns those checks off.

**User IDs.**
- `getuid()` is a stable non-zero number for the current user, derived from the user's security identifier.
- `st_uid` is `getuid()` when the file's owner is the current user. It is also `getuid()` when the owner is the Administrators group and the process is running elevated, because Windows gives files created by an elevated process that owner. Otherwise it is a different number derived from the owner's identifier.

**Permission bits** are computed from the access control list, never assumed.
- The owner's bits come from what the list grants the owner.
- The "other" bits are the union of what the list grants to anyone outside this set: the owner, the current user, the system account, the Administrators group, and the placeholder identities for creator and owner rights. An identity the code does not recognise counts as "other". This errs towards reporting a file as shared.
- The group bits equal the "other" bits.
- A missing access control list means everyone has full access: `0o777`.

So a folder under the user's profile that only the user, the system and administrators can reach reports `0o700`, and a folder that the Users group can read reports `0o755`.

**Creating.** When `open` with `O_CREAT`, `mkdirat` or `mkfifo` is given a mode with no group or other bits, the new object gets an explicit, non-inherited access control list granting only the current user, the system account and the Administrators group. Otherwise it inherits from its parent, as Windows does by default.

## FIFOs

LAD starts a Python worker early and hands it its work later through a FIFO: LAD calls `mkfifo(path, 0o600)`, starts the worker with the path as an argument, and later opens the path for writing with `O_NONBLOCK`, retrying while that fails with `ENXIO` (no reader yet).

Windows named pipes live in their own namespace, not at a path in the file system, and the reader here is an ordinary Python process that this layer cannot change. So:

- `mkfifo(path, mode)` creates a named-pipe server with a unique name, outbound from this process, with the access control list the mode asks for. It also creates an empty marker file at `path`, so that the path exists and can be removed with the folder. The layer remembers the pair.
- `_wsuPipeName(forFIFO:)`, in `WSUDarwin`, returns the Windows pipe name for a FIFO path. Whoever starts the reading process must pass it that name in place of the path. For LAD this is the adapter's process-launch mapping, which already rewrites the worker's command line.
- `open(path, O_WRONLY | O_NONBLOCK)` on a FIFO path fails with `ENXIO` until a reader has connected, then returns a descriptor over the server end.
- `lstat` on the path reports `S_IFIFO`.
- Closing the descriptor disconnects the pipe, which the reader sees as end-of-file. The server handle is released when the descriptor is closed or the marker file is removed through this layer.

This covers a FIFO written by the shimmed process and read by another process. A FIFO read by the shimmed process, or opened by both ends inside it, is not needed by LAD and fails with `ENOTSUP`.
