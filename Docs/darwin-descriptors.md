# File descriptors and the POSIX layer: design

This is the design of `WSUDarwin`, the stand-in for Apple's `Darwin` module (PLAN.md work package 2.2), and of the parts of FoundationCompat and the standard overlay that tie it to Foundation. It covers what a Mac app does with POSIX file and process calls, and what those calls mean on Windows.

Parts of it are security-relevant: who owns a file, who may use it, how a private file is created, and how a file is found without being led astray by a link. LAD decides whether its folders are private from the answers.

## Descriptors are the shim's own

A descriptor is an entry in a table that `WSUDarwin` keeps. It is not a descriptor of the C runtime, and no function in `WSUDarwin` makes, uses or closes one. The reasons:

- **POSIX keeps state per descriptor that the C runtime does not.** The non-blocking flag, `FD_CLOEXEC`, an advisory lock shared by duplicates, and whether the descriptor owns its file or borrows it all need a place to live.
- **The files must be opened the POSIX way.** A file that is open can be renamed and removed; a directory can be opened and used as the start of a lookup. The C runtime opens files in a way that allows neither.
- **Foundation's file handles have no descriptor.** On Windows a `FileHandle` wraps a Win32 handle. Its `fileDescriptor` is marked unavailable, and it has no public initializer that takes a Win32 handle. Its only tie to descriptors is `init(fileDescriptor:closeOnDealloc:)`, which reads the handle out of a C runtime descriptor and then goes its own way:
  - With `closeOnDealloc: true` it duplicates the descriptor's handle, keeps the duplicate, and closes the descriptor.
  - With `false` it keeps the descriptor's own handle, and closes that handle when the file handle goes all the same, leaving the descriptor dangling.

  So a descriptor and a file handle cannot simply be two views of one C runtime descriptor. A table of the shim's own can record which of the two owns the file.

## The table

A descriptor is a small non-negative integer naming an entry:

| Field | Meaning |
| --- | --- |
| handle | The Win32 handle |
| kind | Regular file, directory, pipe, FIFO server, character device, socket |
| access | Read, write or both |
| description | What duplicates share, as an open file description does on POSIX: the status flags (`O_NONBLOCK`, `O_APPEND`) and the `flock` lock |
| descriptor flags | `FD_CLOEXEC` |
| ownership | Owned by the table, borrowed from a `FileHandle` (held weakly), or one of the process's standard handles |

Rules:

- Descriptors 0, 1 and 2 are entries over the standard handles. In a process without a console the three numbers are taken all the same, so that the first descriptor opened is 3, and calls on them fail with `EBADF`.
- A new descriptor is the lowest free number at or above the requested minimum, as POSIX requires.
- `close` on an owned entry closes the handle. On a borrowed entry it only removes the entry.
- A borrowed entry is dead once its `FileHandle` has been closed or has gone: every operation on it fails with `EBADF`, and the number may be reused. Nothing tells the table when that happens. It notices when the descriptor is next used, when its number is wanted, at the next `flock`, and when the app closes the file handle through the pinned `close()`.
- A call that is working on an entry keeps it alive, so `close` on one thread never pulls a handle from under a `read` on another.
- The table is safe to use from any thread.
- Every handle the layer creates is non-inheritable. `FD_CLOEXEC` is recorded and reported, but nothing is inherited either way; a child process gets exactly the handles its launcher passes.

### Working with Foundation

Members of `FileHandle` are pinned in the standard overlay and forward to FoundationCompat. Inside shim modules the pins do not apply, so shim code calls the FoundationCompat functions directly.

- **`fileDescriptor`** returns the descriptor of an entry over the file handle's Win32 handle. If the table has none, it makes a borrowed one and remembers the `FileHandle` weakly. Asking again gives the same number, and the standard handles give 0, 1 and 2.
- **`FileHandle(fileDescriptor:closeOnDealloc: true)`** hands the file over. The entry's handle is wrapped in a C runtime descriptor for the length of Foundation's initializer, which duplicates it and closes the descriptor and the original. The entry is then pointed at the file handle's handle and borrows it. There is one handle before and one after, and nothing is left in the C runtime's table. This transient descriptor is in FoundationCompat; it is the only way Foundation offers.
- **`FileHandle(fileDescriptor:closeOnDealloc: false)`** gives the file handle a duplicate of its own, on the same open file, and the table keeps its handle. Foundation's own `false` cannot be used, because it closes the handle it was given.
- **A borrowed descriptor is never handed over.** A file handle made over a `Pipe`'s descriptor, or over 0, 1 or 2, gets a duplicate whatever `closeOnDealloc` says. Otherwise `FileHandle(fileDescriptor: 1, closeOnDealloc: true)` would close the process's standard output at once.
- **`close()` and `closeFile()`** close the file handle and then tell the table, so that a descriptor borrowed from it, and a lock held through that descriptor, end at once.
- **The six initialisers by path and URL** (`FileHandle(forReadingAtPath:)`, `(forWritingTo:)` and the rest) open the file through `open`, which shares deletion, and the file handle takes it over from the descriptor, which then goes. A file the app holds can so be removed and renamed, as on a Mac; Windows Foundation's path initialisers do not share deletion. Docs/mac-file-semantics.md, "A file held open" (work package 2.10).

In the first two cases there is one handle on the file and one owner of it. A pipe therefore closes when its owner closes it, and the other end sees end-of-file.

## Function by function

Errors are reported the POSIX way: return -1 and set `errno`, mapped from the Win32 error. `errno` and the `E…` numbers are the C runtime's, so that an error means the same to Foundation.

**`open`, `openat`.** `CreateFileW` for a path that is absolute or relative to the working directory. For a path relative to a directory descriptor, `NtCreateFile` with that directory's handle as the root, so that the lookup starts at the directory that is open and cannot be redirected by renaming or replacing an ancestor. LAD uses `openat` with `O_NOFOLLOW` as a defence against exactly that.

- Sharing: read, write and delete, so that an open file can be renamed or removed.
- `O_CREAT` and `O_EXCL` map to the creation disposition. `O_EXCL` never creates through a link.
- `O_TRUNC` is applied through the handle after the checks below, not as part of the open, so that an open with `O_NOFOLLOW` can never truncate through a link and an open that fails changes nothing.
- `O_DIRECTORY` fails with `ENOTDIR` on anything else. A directory opens for reading only (`EISDIR` otherwise).
- `O_NOFOLLOW` opens the reparse point itself and fails with `ELOOP` if the final component is a link. Every reparse point that stands for another name counts: symbolic links, junctions, mount points.
- `O_APPEND`: every write through the descriptor goes to the end of the file.
- `O_EVTONLY`: attribute access only, and a directory is not held open ("A directory opened for its events").
- `O_SHLOCK` and `O_EXLOCK` take the lock as `flock` does (below) before `O_TRUNC` cuts the file, and with `O_NONBLOCK` fail with `EWOULDBLOCK`. A file the open created stays if the lock is refused. A FIFO cannot be locked (`ENOTSUP`).
- The mode argument: see "Ownership and permissions".
- A lookup relative to a descriptor cannot contain `..`: the system resolves below the handle and cannot climb. It fails with `ENOTSUP`.

**`read`, `write`, `pread`.** `ReadFile` and `WriteFile`. For a pipe, `O_NONBLOCK` is the pipe end's no-wait mode, which the system keeps with the end as POSIX keeps the flag with the description. A read with nothing available fails with `EAGAIN`; a read from a pipe whose writer has gone returns 0. A write to a pipe whose reader has gone fails with `EPIPE`; there is no `SIGPIPE`, so `F_SETNOSIGPIPE` succeeds and does nothing. A non-blocking write of up to `PIPE_BUF` bytes goes through whole or fails with `EAGAIN`; a longer one is cut to the room the pipe reports.

**`fstat`, `lstat`, `stat`.** From the handle: size, times, link count (zero for a file removed while open), file index as `st_ino`, volume serial number as `st_dev`, and the type, including `S_IFLNK` for a link under `lstat` and `S_IFIFO` for pipes and FIFOs. Owner and permission bits, and the flags (`st_flags`): see below.

**`chmod`, `fchmod`, `fchmodat`, `access`.** The mode is the access control list of "Ownership and permissions". `fchmodat` takes `AT_SYMLINK_NOFOLLOW`. `access` asks Windows, by opening the item with the rights in question; whether it may be executed is the mode's to say.

**`clonefile`.** Fails with `ENOTSUP`, as on a Mac volume that cannot clone, and callers copy instead: `copyfile` with `COPYFILE_CLONE` clones where the volume can.

**`fcntl`.** `F_GETFL` and `F_SETFL` (`O_NONBLOCK`, `O_APPEND`), `F_GETFD` and `F_SETFD`, `F_DUPFD` and `F_DUPFD_CLOEXEC` (a duplicated handle in a new owned entry at or above the argument, sharing the original's description), `F_SETNOSIGPIPE`, `F_FULLFSYNC`. Anything else fails with `EINVAL`.

**`fsync`.** `FlushFileBuffers`. Windows flushes only through a handle that may write, and Mac code syncs a directory it opened for reading to make a rename durable. So for a descriptor opened for reading the same file or directory is opened once more for writing and flushed through that.

**`poll`.** A regular file is always ready. A pipe is readable when it has bytes; a pipe whose other end has gone reports `POLLHUP` on either end, as Darwin does. An anonymous pipe cannot be waited on, so the descriptors are looked at again after a pause that starts at 1 ms and grows to 10 ms.

A pipe's writing end reports no room both when it is full and when a reader is waiting with a large buffer, which is how a child process waits for its input. The two cannot be told apart. So a pipe counts as writable until a write to it has failed, and after that again when it reports more room or a growing pause has passed. A waiting reader is never left waiting, and a full pipe costs its writer an occasional retry instead of a spin.

**`flock`.** See its own section.

**`rename`, `renameat`, `renamex_np`.** By handle, with POSIX semantics: the destination is replaced in one atomic step, even while it is open. `RENAME_EXCL` renames without replacing and fails with `EEXIST`; the check and the rename are one step in the file system, which LAD relies on to publish a design without overwriting another. A name that differs from the file's own only by case is not "in the way". `RENAME_SWAP` is three renames through a temporary name in one NTFS transaction (`Sources/Darwin/TransactedRenames.swift`; Docs/mac-file-semantics.md, "Replacing an item"), so it is atomic too; where there is no transaction they are made one after the other and undone if one fails, and a crash between them can leave the second item beside its place, as `<name>.wsu-swap-<random>`. A rename Windows refuses for a moment, because a handle somebody else holds is in the way, is tried again for about two seconds; one the access control lists explain fails at once (Docs/mac-file-semantics.md, "Refused for a moment").

**A folder renamed around its open files.** A Mac renames a folder whatever is open inside it; Windows refuses while any file of it is open through a name in the folder. Mac code holds such a file itself: LAD locks `.in-use` in a runtime it is retiring and renames the runtime's folder with the lock held, and refused here no retired runtime, a gigabyte each, was ever reclaimed. A file open through a name outside the folder is not in the way (measured: through a hard link beside the folder the folder renames, and the handle is the file still, with a lock taken through it held). So when a rename of a folder is refused, each regular file of the folder that this process has open by a descriptor of the table's own is opened again through a hard link made beside the folder, which is removed at once, and the descriptor and its duplicates go on over that handle: the same file at the same position, open as a file whose name was removed is open on a Mac. The rename is then tried again, as after any refusal that passes (`HeldFiles.swift`, called from the rule for such refusals, so `FileManager.moveItem` has it too). A `flock` lock goes with the descriptor: the marker, named by the file, stays where it is, and the byte is locked through the new handle, for a shared lock before the old handle lets go, for an exclusive one after, since two handles cannot both hold it. In that instant the marker is the lock: another locker of this layer that gets the byte finds the marker, lets go and looks again, as for a lock a child holds. A program that locks the byte with `LockFileEx` and knows no markers could take it then, if it was waiting for it at that instant; the byte is asked back for two seconds, and failing that the file is left as it was and the rename stays refused. Nothing comes in between: a call that uses a regular file's position or its lock (`read`, `write`, `pread`, `flock`, `F_DUPFD`) and the going over keep each other out, by the open file description. A file whose opening somebody else shares, a child process or a file handle, is left as it is, since it is in the way all the same.

**`unlinkat`, `unlink`, `rmdir`, `mkdirat`.** Relative to the directory handle, as `openat` is. Removal is the POSIX kind: the name goes at once, even while the file is open. `AT_REMOVEDIR` (and `rmdir`) removes a directory; without it a directory fails with `EPERM`. A link to a directory is removed as a file is. A removal refused for a moment is tried again, as a rename is.

**`copyfile`.** Data copies, with `COPYFILE_CLONE` (never replaces an existing destination; the system clones blocks where the volume can), `COPYFILE_DATA`, `COPYFILE_ALL`, `COPYFILE_EXCL` and `COPYFILE_NOFOLLOW_SRC`. Anything else fails with `ENOTSUP`. The copy takes its access control list from the folder it is made in.

**`getxattr`, `setxattr`, `removexattr`, `listxattr` and their `f` forms.** An extended attribute is a named data stream of the file or directory, opened relative to the file's handle, with Darwin's flags, errors and size semantics. Setting one leaves the modification time. Names are compared without case, as NTFS compares stream names. Docs/mac-file-semantics.md, "Extended attributes" (work package 2.10).

**`fts_open`, `fts_read`, `fts_set`, `fts_close`.** The walk Mac code makes of a folder it is about to change or remove: physical (a link is reported as itself and never followed), by full paths, in the order the file system lists a folder. A folder is visited before what is in it and again after, and is listed only when the walk moves on from its first visit, so that a caller who has just given itself the folder back finds what is in it; one that cannot be listed is reported as such (`FTS_DNR`). Paths are the root as the caller gave it with each name added, so a path in a Mac app's form stays in it. A walk that follows links, an order of the caller's and `fts_children` trap by name.

**`proc_pid_rusage`.** A process's memory (`ri_phys_footprint`: its private committed memory) and the bytes it has written (`ri_logical_writes`: what its write calls have moved, pipes and devices with files). Windows keeps no count of the space a process takes without a write call, by setting a file's size or through a mapping (`Docs/process-and-sandbox.md`, "What it does not match").

**`kill`.** Signal 0 tests whether the process exists. A signal that ends a process unless the process handles it ends it at once, with no chance to handle it: `SIGKILL`, `SIGTERM`, a fault's (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGFPE`, `SIGTRAP`, `SIGABRT`), and `SIGHUP`, `SIGINT`, `SIGQUIT`, `SIGPIPE`, `SIGALRM`, `SIGUSR1`, `SIGUSR2`. The exit code is the one Foundation's `Process` reads back as that signal: for a fault's signal the status Windows ends a process with for that fault, for the others `0xC0000000` and the signal's number (a test that stands for a crash of a child sends it `SIGSEGV`). A signal that stops or continues a process, or that a process ignores unless it asks for it, fails with `EINVAL`. A process ID is the Windows process ID. Process groups are not supported (`ENOTSUP`).

**`confstr`.** `_CS_DARWIN_USER_DIR` and `_CS_DARWIN_USER_CACHE_DIR` are folders of the layer's own, `%LOCALAPPDATA%\WSU\User` and `%LOCALAPPDATA%\WSU\Caches`, private to the user and there when the call returns; `_CS_DARWIN_USER_TEMP_DIR` is the process's temporary folder. A program's own `LOCALAPPDATA` and `TEMP` decide, so a test that sets them has folders of its own.

**`proc_listpids`, `proc_listchildpids`, `dlsym`.** Process IDs are Windows', by user or by parent. `dlsym(RTLD_DEFAULT, …)` finds what a loaded Windows module exports: a name only Darwin has is nil, which is how Mac code asks.

**`truncate`, `getdtablesize`.** `truncate` cuts or grows a file by its path, as `ftruncate` does by its descriptor. The table holds 65,536 descriptors, and asking `fstat` about every number is quick.

**`sysctlbyname`.** `hw.memsize`, `hw.ncpu`, `hw.logicalcpu`, `hw.physicalcpu` and `kern.hv_vmm_present`, with Darwin's rules for the buffer's size. Any other name fails with `ENOENT`, and setting one with `EPERM`. The last is 0 on a computer whose Windows runs on a hypervisor of its own.

**`malloc_zone_statistics`, `task_info`.** The first walks the process's heap, which is `malloc`'s, for a zone of nil; there are no others. The second answers `TASK_VM_INFO` for this process, with the members Windows has an answer to; `phys_footprint` is the private bytes, as `proc_pid_rusage` gives them. Any other zone or flavor traps by name.

**`EWOULDBLOCK`** is `EAGAIN`, one number, as on Darwin; the C runtime has two.

**File-system dispatch source.** `DispatchSource.makeFileSystemObjectSource` on a directory descriptor delivers `.write` when an entry is created, removed or renamed in the directory, using the system's directory change notifications on a handle of its own. The watch follows the directory, not its path. Cancelling stops the watch and then runs the cancel handler.

On a regular file it delivers `.funlock` when a `flock` lock on the file is let go, however its holder let it go: the watch asks for the lock's byte with a request that waits in the system, and lets it go at once (`LockWatch.swift`). A lock taken while the watch saw the file free is noticed within half a second, so one held for less can come and go unseen; so can one handed straight to another request that was waiting for it. A lock that only a child holds is looked at every 10 ms.

Any other source has nothing behind it and traps when started.

**The native API.** `NtCreateFile` and a few of its relatives do what Win32 cannot: open below a handle, rename without replacing in one step, remove the POSIX way. The SDK declares them but names no import library, so they are looked up in `ntdll.dll` at run time.

## A directory opened for its events

On a Mac a folder can be renamed whatever is open inside it; Windows refuses while anything inside it is. A descriptor opened with `O_EVTONLY` is there to be watched and asked what it is, often for as long as the app runs, and an app does not expect it in the way of renaming a folder above it. So for a directory such an entry holds no handle on it: it keeps the directory's 128-bit number and a handle on the volume's root, and each call opens the directory by its number and closes it again (`UnheldDirectory.swift`).

- The number stays the directory's when it, or a folder above it, is renamed. A number used again for another item carries another sequence number, so it is never taken for that item.
- Once the directory is removed, `fstat` gives its last known status with no links, and every other call fails with `ENOENT`.
- `dup` and `F_DUPFD` copy the entry. A `FileHandle` made over the descriptor, and whatever else needs the handle itself, makes the entry hold the directory from then on.
- A dispatch source has a handle of its own on what it watches until it is cancelled, opened by path, since Windows gives no change notifications through a handle opened by a number (measured: `ERROR_INVALID_PARAMETER`), so a folder above a directory being watched can be renamed only after that.
- With `O_SHLOCK` or `O_EXLOCK`, for the root of a volume, and on a volume that opens nothing by number (a file server's), the directory is held as any other.

Every other directory descriptor holds its directory: `openat`, `flock` and a sandbox's launch depend on that.

## Ownership and permissions

This part is security-relevant. LAD checks that its build folder is private with `st_uid == getuid() && (st_mode & 0o777) == 0o700`, and creates private files with mode `0o600`. A layer that always answers "private" turns those checks off. Nothing here is assumed: every answer is computed from the object's security descriptor, and every doubt is resolved towards "not mine" and "shared".

**User IDs.**
- `getuid()` is a stable non-zero number for the current user: the last component of the user's security identifier.
- `st_uid` is `getuid()` when the file's owner is the current user. It is also `getuid()` when the owner is the Administrators group and the process is running elevated, because Windows gives files created by an elevated process that owner. Otherwise it is a number derived from the owner's identifier that is guaranteed to differ from `getuid()`, and is never 0.

**Permission bits.**
- The "other" bits are the union of what the list grants to anyone outside this set: the owner, the current user, the system account, the Administrators group, and the placeholder identities for creator and owner rights. An identity the code does not recognise counts as "other".
- Entries that only pass on to children count for "other" too, and denials are not subtracted. The right to rewrite the list or take ownership counts as everything.
- The group bits equal the "other" bits.
- The owner's bits come from what the list grants the owner, plus whatever "other" has, less what it denies the owner.
- A missing access control list means everyone has full access: `0o777`. So does a security descriptor that cannot be read, which is also reported as somebody else's.
- **Execute bits of a regular file** come only from entries of the file's own. Windows passes the right to execute on to every file in a folder, so before this rule every file was a program to `isExecutableFile(atPath:)` and to the launcher, where a Mac gives a new file `0o644` and a file is a program only once given the bit (LAD's discovery tests write a plain file, or set `0o644`, and expect it not to be found). So an entry marked as inherited grants a regular file no execute bit, to anyone, and the right to rewrite the list counts as reading and writing only. A program Windows runs, a file named `*.exe` or `*.com` (what a Mac app names `claude` is `claude.exe`), keeps the bits the whole list gives it; so do directories (searching), links and pipes. Nothing else is read differently: an entry that grants only execution grants no reading or writing of the contents, so no file that was shared reads as private.

So a folder that only the user, the system and administrators can reach reports `0o700`, and a folder that the Users group can read reports `0o755`. A user's temporary directory is not necessarily the first kind: on the machine this was developed on it is open to another account and to every packaged application.

**A mode becomes a list by one rule,** at creation and afterwards:
- A mode with no group or other bits gives an explicit list, protected from inheritance, that grants the current user what the owner's bits say and the system account and the Administrators group everything. Nobody else is named; a directory's list also carries the private mark. A directory's mode says nothing of what is inside it, so one that its owner may search passes on everything to them, and what it withholds is an entry that denies it and passes on to nothing (files in a `0o500` folder can be written, and take no other names); one that may not be searched passes on what its mode says. Inside a private folder most such modes take the folder's list instead ("Inside a private folder", below).
- Any other mode leaves the object with the list its folder passes on, as Windows does by default. Windows has no "group" and "other" to grant to, and naming Everyone would share the object more widely than its folder does. Such a mode without the owner's write bit sets the read-only attribute on a file. A directory has no such attribute: what such a mode withholds from its owner (listing it; adding to it and removing through it what is inside; searching it) is one entry of its own, first in the list, that denies it to the current user and passes on to nothing. So a `0o555` folder takes no new items, by whatever program of the user's, and reads back as not writable. Such a mode with the owner's execute bit gives a regular file one entry of its own besides: the right to execute, and nothing else, for the current user. That entry is the file's execute bit; the group's and other's execute bits have no entry to record them.

**Creating.** `open` with `O_CREAT`, `mkdirat` and `mkfifo` apply the rule in the creating call, so a private object is never open to others for a moment. If the private list cannot be built, nothing is created. A file created with a shared mode that lets its owner execute it gets its execute entry through a second handle right after creation (`ReOpenFile`, with the rights to the list that its creator has): for that moment it is not yet executable. A private directory's list is set once more after creation: the system takes a list given in the creating call as one that takes no part in automatic inheritance, and then does not mark what is created inside as inherited, so that a file written there would read as executable. The entry of a shared directory that withholds something from its owner is set then too.

**A private directory's list passes on to what is created inside it.** POSIX does not need that: nobody can reach into a directory they may not search. Windows does, because by default a user may open a file by its full path without the right to search the folders above it.

**Changing.** `chmod` has no function of its own in the module; FoundationCompat reaches it for `FileManager`. It applies the same rule to an existing object. A directory's change is carried on to whatever inside it inherits from it.

**Inside a private folder** (`PrivateFolder.swift`). On a Mac every process of the user's can open the user's private files; Codex's sandbox there is a profile on the user's own processes. On Windows a program of the user's may run as another account: Codex's sandbox runs commands as accounts of its own (`CodexSandboxOffline`) and reaches a workspace only through an entry Codex adds to the folder's list, which reaches what is inside by inheritance. A list protected from inheritance shuts it out. LAD fills the `0o700` workspace it gives Codex with `0o700` folders and `0o600` files; each with a list of its own, Codex could open none of them. So:

- A private directory's list carries the private mark: an entry for the capability `wsu.madePrivate`, which no process is given, granting `SYNCHRONIZE` and passing on to nothing. It says the layer made the folder private.
- A folder keeps what is made in it private when, above it through folders that inherit, there is a folder with a list of its own that carries the mark; that folder and every one down to this are the current user's; and whatever this folder passes on to anybody but the user, the system, administrators and a sandboxed launch, the marked folder grants them on itself. An entry somebody added in between, or one a folder moved in from elsewhere still carries, makes it not one. A launch's entry is the launcher's grant of a folder to the app's own child (`Docs/process-and-sandbox.md`): only that child holds the launch's capability, recognised by its form (`_wsuLaunchCapabilityTag`), and a process in an AppContainer is let in only where the list also lets in the user it runs as, so on a private list it admits nobody but the user's child, as a Mac's sandbox lets its child into the user's private files below its folders. Any other capability is somebody else's: a packaged app may hold it.
- There, a private mode that gives the owner reading and writing (and searching, for a directory) takes the folder's list, with the mark as an entry of its own, and for a file its owner may execute the execute entry. The folder's list is private, so the object is as private as with a list of its own, and what the folder's owner grants on the folder later reaches it. A mode that withholds from its owner (`0o400`, `0o500`) keeps a list of its own, as a FIFO's marker does: the folder's would give more than the mode says. `open` and `mkdirat` create the object with its own list and give it the folder's once it exists; `chmod` gives it the folder's.
- What was made private stays private when its folder opens up. Before `chmod` gives a private folder a shared mode, and before `rename` moves an item out of a private folder into one that is not, every object below that carries the mark and takes its folder's list gets that list as its own, protected (a regular file's inherited entries lose the right to execute, which they did not give it). Windows keeps a moved item's list as it was and works it out again from the new folder's the next time that changes. What was made without a mode, or with a shared one, follows its folder, as a Mac's `0o644` file is readable once its folder is. If an object cannot be locked, the call fails.
- Costs. What the user, an administrator or the system grants on a private folder reaches what was made private in it, including what was made before; on a Mac a folder's access entries reach only what is created afterwards, and never widen a mode. Such an object reads as shared once its folder grants somebody else. A folder somebody else owns is not a private folder, so what LAD makes private in a folder Codex made keeps its own list, which Codex cannot open. A hard link that Foundation makes to such a file elsewhere is not locked. Each private creation, and each rename between folders, opens every folder up to the marked one.

**`FileManager`.** Mac code makes most of its private folders and files through `FileManager`, and Windows Foundation takes `.posixPermissions` for the read-only attribute alone and reports every item as private and owned by user 0. The standard overlay pins the members that take or report a mode:

- `createDirectory(at:…)` and `createDirectory(atPath:…)` with a mode create the directory with its list, as `mkdirat` does. With intermediate directories, every directory the call creates gets the mode and directories already there are left alone, which is what Apple documents ("the new directory and any newly created intermediate directories").
- `createFile(atPath:contents:attributes:)` with a mode writes the contents to a new file beside the destination, created with its list, and renames it over the destination. The contents are never in a file more open than was asked for.
- `setAttributes(_:ofItemAtPath:)` with a mode changes the item's list.
- `attributesOfItem(atPath:)` reports the permissions, owner, group, file number and link count that `lstat` reports. One exception: a mode with group or other bits that was set through `FileManager` and that the lists could not say is reported as it was set, while the lists give what they gave then (Docs/mac-file-semantics.md, "A mode with group or other bits"). `lstat` itself never does.
- A call that carries no mode goes to Foundation unchanged. On a Mac it would follow the umask; here that is "inherit", which by the execute rule above reads as a Mac's `0o644` where the folder lets the owner read and write.

**Where the execute rule falls short.** A folder whose list was set without automatic inheritance (`SetFileSecurityW`, or given in the call that created it, as Python's `os.mkdir(path, 0o700)` does) passes on entries the system does not mark as inherited, so a file created in it reads as executable. `FileManager.copyItem` of a script gives the copy its folder's list, so the copy is no program, where a Mac's copy keeps the mode. A file's group and other execute bits are never set by a mode.

## `flock`

A POSIX lock belongs to the open file description. Every descriptor duplicated from it holds the lock, in whatever process, and the lock lasts until the last of them is closed. LAD leans on that: it gives a worker process a duplicate of a locked descriptor as its standard input, so that a build folder stays leased while the worker lives, even if LAD has crashed.

No single Windows mechanism behaves so. Two are used together.

**A byte-range lock, among the living.** One byte at a fixed offset far beyond any real data is locked, shared or exclusive. The lock is then advisory, as on POSIX: it excludes other lockers and never blocks ordinary reads and writes. The system arbitrates, and a blocking request waits in the system. A process that does not use this layer and locks the same byte with `LockFileEx` takes part. But a byte-range lock belongs to the process that took it. A child that inherits the handle does not hold it, and it is gone when its taker dies.

**A marker, for what the first cannot do.** While a lock is held, its description also holds a handle on a named kernel object. The name is made from the file's identity (volume and file number) and the kind of lock, in the namespace all sessions share. The object exists for as long as anybody has a handle on it.

- To take a lock, the byte is locked first, then markers are looked for. A marker found while the byte is held belongs to nobody living, so it is a lock left with a child, and it counts: an exclusive marker refuses every request, a shared one refuses an exclusive request.
- To release, the marker is closed first and the byte unlocked after, so a marker of a living holder never exists without its byte.
- `LOCK_NB` fails with `EWOULDBLOCK`. A blocking request that is refused by a marker looks again after a pause, as `poll` does; a process's end cannot be waited for by name.
- Duplicates share the description, and so the lock and its marker.
- Converting between shared and exclusive is unlock then lock, which is not atomic. A failed non-blocking conversion leaves the file unlocked, as on BSD.

**Why a kernel object and not a part of the file.** An alternate data stream of the file, opened with sharing modes that mirror the two kinds of lock, would let the system's sharing check do the arbitration. It was measured and set aside:
- While a stream is held for an exclusive lock the whole file cannot be copied (`CopyFileEx` fails with a sharing violation). No advisory lock may cause that.
- Creating the stream changes the file's change time, needs the right to write to the file, and fails on a file with the read-only attribute.
- Only some file systems have streams.

A kernel object changes nothing on disk and blocks nothing. It follows the file through a rename and outlasts its unlinking, because it is named by the file's identity and not its path. It disappears by itself when its last holder has gone.

**Giving a lock to a child.** A child holds a lock by holding the marker's handle; it needs to do nothing and knows nothing of it. Whoever starts a process calls `_wsuWithLockHandles(heldThrough:_:)` with the descriptors it gives the child as standard streams, and adds the handles it is called with to the handles the child inherits.

- The handles are duplicates that can be inherited, made for the one launch and closed when the call returns.
- The child should be created with an explicit list of the handles it inherits. A process created with inheritance on and no list gets every inheritable handle in the process, so a lock could end up held by an unrelated child that was started at the same moment. Foundation's `Process` creates children that way.

**Limits.**
- A child that is not given the handle does not hold the lock.
- `LOCK_UN` in the parent does not release what a child holds; on Darwin it would. The difference errs towards "locked".
- A file with no identity on its volume has no marker. Its lock works among the living and cannot be given to a child.
- A lock held through a descriptor that a `FileHandle` owns ends when the file handle is closed. If the file handle is let go of without being closed, the marker lasts until the table next notices: at the next `open` or `flock` in the process.
- Anybody on the machine can create an object with a marker's name and so make a file look locked. That can deny a lock; it cannot grant one, and it cannot release one.
- A pipe fails with `ENOTSUP`.

**A directory** has no bytes to lock, so its marker is the whole lock. Whoever takes one makes its own marker, then looks for the other kind, and gives its own up if it finds one: of two requests that conflict at least one sees the other. When both do, neither has the lock, and a request that may wait tries again. A waiting request looks again after a pause; there is nothing to wait on.

## File flags

`chflags`, `lchflags`, `fchflags` and `st_flags`. What Windows can hold:

- `UF_HIDDEN` is the hidden attribute.
- `UF_IMMUTABLE` on a file is the read-only attribute, which the system enforces. `chmod` sets the same attribute on a file with a shared mode its owner may not write, so such a file reports the flag. A file with it can still be renamed and removed; on a Mac it cannot.
- `UF_IMMUTABLE` and `UF_APPEND` on a folder are one entry of its access control list that denies everyone adding to the folder, removing it and removing through it what is inside, or only the last two. The entry passes nothing on. `rename`, `unlink` and `rmdir` refuse to move the folder itself (`EPERM`), and `chmod` refuses to change it. What is inside can still be removed by whoever may remove the item itself, which Windows allows by the item's own list.
- `SF_DATALESS` is reported for a file whose contents are in the cloud.
- Any other flag fails with `ENOTSUP`.

## Clocks

`clock_gettime` and `clock_gettime_nsec_np` read Darwin's clocks from Windows': `CLOCK_MONOTONIC` and `CLOCK_MONOTONIC_RAW` count the time the machine slept (`QueryInterruptTimePrecise`), `CLOCK_UPTIME_RAW` and the Mach clocks do not (`QueryUnbiasedInterruptTimePrecise`). All count in 100 ns.

## FIFOs

LAD uses FIFOs in three ways, all in a build folder (`Docs/process-and-sandbox.md`, "What LAD does"):

- It starts a Python worker early and hands it its work later: it calls `mkfifo(path, 0o600)`, opens the path for reading and writing with `O_NONBLOCK`, starts the worker with the path as an argument, and writes one line whenever it has the work, which may be before the worker has opened the FIFO.
- It makes a FIFO while the worker runs, and opens it for writing with `O_NONBLOCK`, retrying while that fails with `ENXIO` (no reader yet): the worker opens the FIFO, by its path, to say that it is ready, and waits for LAD to remove it.
- The worker makes one itself, which LAD only looks for (`lstat`).

Windows named pipes live in their own namespace, not at a path in the file system, and the other process is an ordinary one that this layer cannot change. So:

- `mkfifo(path, mode)` creates the server end of a named pipe with a unique, unguessable name, written by this process only, for local clients only, with the access control list the mode asks for. It also creates an empty marker file at `path`, with the same list, of its own wherever it is, so that the path exists and can be removed with its folder. The layer remembers the pair by the marker file's identity.
- **The marker says what it is to every process.** It has a data stream of its own, `wsu.fifo`, which holds the pipe's name. `lstat` reports an empty file with that stream as `S_IFIFO`, whoever made it; a program that reads the FIFO by its path, which is not this layer's, finds the pipe by it (LAD's runtime does for its worker). The stream is empty for a FIFO that is only there. Anybody who may write an empty file can give it the stream: nothing rests on a FIFO's being one but what `lstat` says. On a volume without streams a FIFO is known to the process that made it only.
- The server end is made with `NtCreateNamedPipeFile`. `CreateNamedPipeW` gives the writing end of an outbound pipe no right to read the pipe's state, and `poll` and a non-blocking `write` need to ask how much room it has and whether its reader has gone.
- `_wsuPipeName(forFIFO:)` returns the Windows pipe name for a FIFO path. Whoever starts the reading process passes it that name in place of the path, where the path is an argument.
- `open(path, O_WRONLY | O_NONBLOCK)` fails with `ENXIO` until a reader has connected, then returns a descriptor over the server end. Without `O_NONBLOCK` it waits for the reader.
- `open(path, O_RDWR)` returns a descriptor at once, as on a Mac, where such a descriptor is its own reader. What is written through it before the reader has the pipe open is kept, up to what the pipe holds (64 KB; a write of at most `PIPE_BUF` bytes is kept whole or refused with `EAGAIN`), and handed to the reader when it is there, by a thread that looks for it: a Windows pipe takes nothing before that. Closed before any reader came, what was kept is dropped, as a Mac drops what nobody is left to read. Reading through such a descriptor is not provided (`EBADF`).
- `lstat` on the path reports `S_IFIFO`.
- Closing the last writing descriptor closes the server end. The reader reads what was written and then sees end-of-file.
- A FIFO carries one conversation: after that, `open` fails with `ENXIO`. Writers that open it while it is open share one end of the pipe, and with it the non-blocking flag.
- Removing the path takes nothing from who has the FIFO open, as on a Mac: what was kept is still handed over, and writing goes on.
- The record goes when the marker file is removed through this layer, or at the next `mkfifo` after it was removed some other way.
- **A FIFO made for a sandboxed child** (`_wsuMakeFIFO`) is a marker and no pipe, with a private list of its own: it can be seen and not opened. A sandboxed child that needs a FIFO it cannot take back again asks the launcher, which makes it so (`Docs/process-and-sandbox.md`, "What the child asks for").
- **A sandboxed child that may write the FIFO's folder** is let in by the launcher, which this layer has told of the FIFO as it is made (`SandboxedLaunches.swift`): to the marker and to the pipe, for reading.

This covers a FIFO written by the shimmed process and read by another. A FIFO read by the shimmed process fails with `ENOTSUP`. A FIFO made by another process is seen (`lstat`), and `open` opens its marker, an empty file, not its pipe.

## Sockets

`socket`, `bind`, `listen`, `accept`, `connect`, `shutdown`, `getsockname`, `getpeername`, `send`, `recv`, `setsockopt` and `getsockopt` work on descriptors of the table, over Winsock (`Sockets.swift`), and `read`, `write`, `poll`, `fcntl`, `fstat` and `close` take such a descriptor. Addresses, constants and error numbers are Darwin's. There are streams over IPv4 and nothing else: `socket` fails with `EAFNOSUPPORT` for another family and with `EPROTONOSUPPORT` for another type, and a `FileHandle` over a socket traps by name.

- Winsock's own socket never blocks; a call that is to wait does so in `WSAPoll`, at most 50 ms at a time. So a timeout (`SO_RCVTIMEO`, `SO_SNDTIMEO`) ends a call with `EAGAIN` and leaves the connection usable, which Winsock's own timeouts do not, `MSG_DONTWAIT` works, and `close` on one thread ends a call that waits on another, with `EBADF`.
- `SO_REUSEADDR` means what it does on a Mac: a port that an earlier socket's connections linger on can be taken, one somebody listens on cannot. Windows' option of that name would let two share a port. Without it the socket asks for the port for itself alone (`SO_EXCLUSIVEADDRUSE`).
- A connection to this computer that nobody takes is refused at once. Windows would ask twice more, over two seconds.
- `SO_NOSIGPIPE` is kept and has nothing to do: there is no `SIGPIPE`, and a write nobody will receive fails with `EPIPE`.
- An option that is not in `Sockets.swift` fails with `ENOPROTOOPT`.

## Where Windows differs

What a reader must know that the sections above do not already say:

- **A directory cannot be renamed while a file inside it is open** through a name in it, by anyone, with any sharing (`EACCES`). The directory itself being open does not matter. Files this process holds open itself are moved out of the way ("A folder renamed around its open files"), and a descriptor opened with `O_EVTONLY` on a directory inside holds nothing ("A directory opened for its events"); another process's file, a handle the table does not own, a mapped file and a directory otherwise open inside stay in the way.
- **A file created with a shared mode reports what its folder gives** for reading and writing, not the mode asked for; its execute bit is the owner's as asked ("Ownership and permissions").
- **A path component that is a file** gives `ENOENT`, not `ENOTDIR`.
- **`O_APPEND` and Foundation.** A `FileHandle` made over an appending descriptor writes at the file position, because Foundation writes for itself.
- **A non-owning `FileHandle`** has a handle of its own. Closing it does not close the descriptor, as it would on a Mac, and for a pipe it keeps the pipe open until it is closed too.
- **`SIGTERM` is not a request.** The process ends at once, as for `SIGKILL`.
- **Making a directory private changes what its contents report,** because the change is carried on to them.
- **What is in a folder its owner may not write can still be removed,** and moved out of it: Windows allows that by the item's own list.
- **Setting only a date on a file whose mode denies its owner writing** fails in Foundation with "no permission". The owner is granted the right to set attributes; Foundation asks for more than that.
- **When elevated,** a private file created with `0o600` reads back as `0o700`: administrators are granted everything.
- **Symbolic links to files** could not be tested on the development machine, which does not let its user create them. Junctions exercise the same code for links to directories.
