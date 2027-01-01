// A Mac's python3, for a test environment's `/usr/bin/python3`:
// Docs/process-and-sandbox.md, "A Mac's Python".
//
// `WSU_VIRTUAL_EXECUTABLES` lets a test environment map a Mac program to a
// Windows one, `/usr/bin/python3=C:\...\python.exe` among them. Mac programs
// that run such a Python, LAD's tests' fake agents among them, rely on its
// being a Unix Python: it opens `/...` paths, writes `\n`, and has `fcntl`,
// `SIGKILL` and process groups. Windows' Python has none of these, cannot open
// a path in a Mac app's form (`/C:/...`: EINVAL) or in a Mac's `/tmp` (`\tmp`
// at the root of the drive), and writes `\r\n` in text mode. So when the
// launcher starts a Python interpreter for a Mac path that
// `WSU_VIRTUAL_EXECUTABLES` names, and only then, the child gets a small site
// folder of the shim's own at the front of `PYTHONPATH`, whose
// `sitecustomize` makes it a Mac's in those respects and changes nothing else
// (`MacPython.source`, which says what in full).
//
// The folder is written out at run time, into the launcher's own folder for
// the user (`%LOCALAPPDATA%\WSU`), named by its contents' digest. Nothing has
// to be shipped beside the app or its tests, and the text always matches the
// launcher that uses it.
//
// Python reads `PYTHONPATH` before its own library, so any module in that
// folder stands for the library's of the same name, and a cached bytecode
// file beside `sitecustomize.py` is run in its place without the source
// being read (measured with Python 3.12). So the folder is the user's alone
// (mode 0700, checked as Mac code checks a private folder), and before each
// use the launcher removes everything in it that is not that one file.

import WinSDK

enum MacPython {
    /// Whether a program a Mac path was mapped to is a Python interpreter:
    /// `python.exe`, `python3.exe`, `python3.12.exe`, or the same with `w`.
    static func isInterpreter(_ program: String) -> Bool {
        let name = (program.parts(separatedWhere: { $0 == "\\" || $0 == "/" }).last ?? program).lowercased()
        guard name.begins(with: "python"), name.ends(with: ".exe") else { return false }
        var middle = name.unicodeScalars.dropFirst("python".count).dropLast(".exe".count)
        if middle.first == "w" { middle = middle.dropFirst() }
        return middle.allSatisfy { $0 == "." || ("0"..."9").contains($0) }
    }

    /// The site folder's name: `wsu-mac-python-` and a digest of its text
    /// (FNV-1a, 64 bits), so that a launcher of another version never uses
    /// a folder written by this one.
    static var folderName: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in source.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let digits = String(hash, radix: 16)
        return "wsu-mac-python-" + String(repeating: "0", count: 16 - digits.count) + digits
    }

    /// The one file the site folder holds.
    static let fileName = "sitecustomize.py"

    private static let lock = NSLock()
    private static var chosenBase: String?

    /// Keeps the site folder somewhere else. For tests.
    static func setBaseFolder(_ folder: String?) {
        lock.lock()
        chosenBase = folder
        lock.unlock()
    }

    /// The folder the site folder is kept in: the launcher's own for the
    /// user, `%LOCALAPPDATA%\WSU`. The process's own `LOCALAPPDATA` is asked
    /// first, so that a run given folders of its own keeps this inside them,
    /// and the system's answer is taken when it names no folder.
    static func baseFolder() throws -> String {
        lock.lock()
        let chosen = chosenBase
        lock.unlock()
        if let chosen { return chosen.backslashed }
        let named = ProcessInfo.processInfo.environment.first { $0.key.caseInsensitiveCompare("LOCALAPPDATA") == .orderedSame }?.value
        guard let local = named.flatMap(SandboxProfile.windowsLocation) ?? Sandbox.localApplicationData() else {
            throw LaunchFailure(
                code: WSUDarwin.EIO,
                message: "The site folder for a Mac's python3 has nowhere to be: the user's local application data folder could not be found. Nothing was started.")
        }
        return local + "\\WSU"
    }

    /// The site folder in `base`, made if it is not there, made the user's
    /// alone, emptied of everything but its one file, and that file written
    /// if it has not this text already. A Windows path with backslashes.
    ///
    /// Throws, and the launch starts nothing, if any of that cannot be done:
    /// a child would otherwise run whatever somebody else left in the folder.
    static func siteFolder(in base: String) throws -> String {
        let base = base.backslashed
        let folder = base + "\\" + folderName
        let file = folder + "\\" + fileName
        let text = Data(source.utf8)
        let manager = FileManager.default
        func failure(_ what: String) -> LaunchFailure {
            LaunchFailure(
                code: WSUDarwin.EIO, message: "The site folder for a Mac's python3, \(folder), \(what). Nothing was started.", path: folder)
        }
        func isLink(_ path: String) -> Bool {
            let attributes = _wsuExtendedPath(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            return attributes != INVALID_FILE_ATTRIBUTES && attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        }
        /// Whether the folder is a folder, the user's, and open to nobody
        /// else: what Mac code asks of a private folder, by the descriptor
        /// layer's reading of its owner and access control list.
        func isPrivate() -> Bool {
            var information = WSUDarwin.stat()
            return WSUDarwin.lstat(folder, &information) == 0 && information.st_mode & S_IFMT == S_IFDIR
                && information.st_uid == WSUDarwin.getuid() && information.st_mode & 0o777 == 0o700
        }

        do {
            try manager.createDirectory(atPath: base, withIntermediateDirectories: true)
        } catch {
            throw failure("could not be made (\(error.localizedDescription))")
        }
        // A link where the folder should be is taken away, never followed.
        if isLink(folder) { Sandbox.removeWithoutFollowing(folder) }
        if !Sandbox.exists(folder) {
            // Another launch may make it at the same moment; what counts is what is there afterwards.
            try? manager._wsuCreateDirectory(
                at: URL(fileURLWithPath: folder), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        if !isPrivate() { try? manager._wsuSetAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        guard !isLink(folder), isPrivate() else {
            throw failure("is not a folder of the user's own that nobody else may open, and could not be made one")
        }

        // Nothing but the one file: whatever else is there Python would run.
        func others() throws -> [String] {
            do {
                return try manager.contentsOfDirectory(atPath: folder).filter { !$0.lowercased().isSame(as: fileName) }
            } catch {
                throw failure("could not be listed (\(error.localizedDescription))")
            }
        }
        for name in try others() { Sandbox.removeWithoutFollowing(folder + "\\" + name) }
        // The file itself: a file of the user's own. A file can be opened by
        // its path whatever its folder's list says, so its owner and its own
        // list count, and are checked as the folder's are.
        func isPrivateFile(mode: mode_t? = nil) -> Bool {
            var information = WSUDarwin.stat()
            return WSUDarwin.lstat(file, &information) == 0 && information.st_mode & S_IFMT == S_IFREG
                && information.st_uid == WSUDarwin.getuid() && (mode == nil || information.st_mode & 0o777 == mode)
        }
        // A link, a folder of the name, somebody else's file or another text is taken away.
        if Sandbox.exists(file), !isPrivateFile() || manager.contents(atPath: file) != text { Sandbox.removeWithoutFollowing(file) }
        if !Sandbox.exists(file) {
            // Written beside the folder and moved in, so that a Python that
            // reads it never finds half of it and the folder never holds a
            // second file.
            let fresh = base + "\\" + folderName + "." + UUID().uuidString + ".new"
            defer { _ = _wsuExtendedPath(fresh).withCString(encodedAs: UTF16.self) { DeleteFileW($0) } }
            let moved = (try? text.write(to: URL(fileURLWithPath: fresh))) != nil
                && _wsuExtendedPath(fresh).withCString(encodedAs: UTF16.self) { from in
                    _wsuExtendedPath(file).withCString(encodedAs: UTF16.self) { MoveFileExW(from, $0, 0) }
                }
            // Another launch may have written it in the meantime.
            guard moved || manager.contents(atPath: file) == text else { throw failure("could not be written") }
        }
        if !isPrivateFile(mode: 0o600) { try? manager._wsuSetAttributes([.posixPermissions: 0o600], ofItemAtPath: file) }
        guard try others().isEmpty, isPrivateFile(mode: 0o600), manager.contents(atPath: file) == text else {
            throw failure("holds something that is not the launcher's, which could not be removed")
        }
        return folder
    }

    /// Whether a folder's name is a site folder's, of this launcher or of
    /// another version of it: `wsu-mac-python-` and sixteen hexadecimal digits.
    static func isSiteFolderName(_ name: String) -> Bool {
        let stem = "wsu-mac-python-"
        let name = name.lowercased()
        guard name.begins(with: stem) else { return false }
        let digits = name.unicodeScalars.dropFirst(stem.unicodeScalars.count)
        return digits.count == 16 && digits.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The child's environment with the site folder at the front of
    /// `PYTHONPATH` and `WSU_TMP` naming the folder a Mac's `/tmp` is in
    /// this process tree, which is this process's (the child may have been
    /// given another temporary folder of its own, as LAD's agents are).
    static func environment(_ environment: [String: String], siteFolder: String, temporaryFolder: String) -> [String: String] {
        // A site folder already there, which this process was given by the
        // Mac's Python that started it, is not passed on twice.
        var result = withoutSiteFolder(environment)
        let existing = result.keys.filter { $0.caseInsensitiveCompare("PYTHONPATH") == .orderedSame }
        let rest = existing.sorted().compactMap { result[$0] }.first { !$0.isEmpty }
        for key in existing { result.removeValue(forKey: key) }
        result["PYTHONPATH"] = rest.map { siteFolder + ";" + $0 } ?? siteFolder
        for key in result.keys where key.caseInsensitiveCompare("WSU_TMP") == .orderedSame { result.removeValue(forKey: key) }
        result["WSU_TMP"] = temporaryFolder
        return result
    }

    /// An environment whose `PYTHONPATH` names no site folder: what a
    /// sandboxed child is given. The folder is for a mapped Python outside a
    /// sandbox; a process that was started by one has it in its own
    /// environment, and a child that inherits that environment would have it
    /// too. A `PYTHONPATH` with nothing left is removed.
    static func withoutSiteFolder(_ environment: [String: String]) -> [String: String] {
        var result = environment
        for (key, value) in environment where key.caseInsensitiveCompare("PYTHONPATH") == .orderedSame {
            let entries = value.parts(separatedBy: ";", omittingEmpty: false)
            let kept = entries.filter { entry in
                let name = entry.dropping { $0 == "\"" }.parts(separatedWhere: { $0 == "\\" || $0 == "/" }).last ?? ""
                return !isSiteFolderName(name)
            }
            guard kept.count != entries.count else { continue }
            if kept.allSatisfy(\.isEmpty) { result.removeValue(forKey: key) } else { result[key] = kept.joined(separator: ";") }
        }
        return result
    }

    /// The site folder's `sitecustomize.py`.
    static let source = #"""
"""A Mac's python3, for a test environment's /usr/bin/python3.

WinSwiftUI's launcher puts this folder at the front of PYTHONPATH when it
starts a Python interpreter for a Mac path that WSU_VIRTUAL_EXECUTABLES names
(a test environment's /usr/bin/python3), and nowhere else; see WinSwiftUI's
Docs/process-and-sandbox.md, "A Mac's Python". On a Mac that program is a Unix
Python, and Mac programs, test fixtures among them, rely on the ways below in
which it differs from Windows' Python. This makes them as on a Mac:

1. Paths. Python's file functions take a path in a Mac app's form,
   /C:/Users/me/..., as the drive path it names, and a path in a Mac's shared
   temporary folder, /tmp/... (or /private/tmp, /var/tmp, /private/var/tmp), as
   the same path in the folder WSU_TMP names, which is the app's /tmp. Only a
   path that is wholly in one of those forms is read differently: read
   Windows' way it names nothing. That is open and io.open, the os functions
   that reach a file by its path, os.path's queries, and pathlib, whose
   Path("/C:/x") is Path("C:/x"). And a path this Python makes up itself is
   in the app's form, as the app compares it with its own and takes a path
   for an absolute one by its first slash: os.getcwd() and the text of a
   pathlib path, str(Path("C:/x/y")), are /C:/x/y, with a Mac's slashes, a
   relative path's too; so is what os.path's join, normpath, abspath,
   realpath and relpath make of a path in that form, and abspath and realpath
   of a relative one. os.fspath(path) stays Windows' own form, for what is
   not Python. An error about a file names the path as the program gave it.
   A folder in that form on sys.path is looked in.
2. Line ends. A file opened in text mode for writing, and standard output and
   error, write "\n" as it is written, where Windows' Python writes "\r\n".
   Reading is as before: universal newlines, as on a Mac.
3. Programs. A program started through subprocess whose name is a Mac path
   that WSU_VIRTUAL_EXECUTABLES names (/bin/sh, /bin/sleep) is the program the
   table names, as for the app itself; and its arguments and working
   directory reach it as the launcher gives a Windows program the app's: a
   path in a Mac app's form, whole or inside an argument, and a path in /tmp
   that begins an argument or follows an = in it, in Windows' form; so do the
   values of its environment but PATH's. A shell is given a script that holds
   such a path as the launcher gives it one (MacShell.swift).
4. A child and a pipe being read. On a Mac a child may share its parent's
   standard input while a thread of the parent reads it. On Windows such a
   pipe is synchronous, and a child that shares it cannot start until the
   parent's read ends (measured: Git's sh and Python both stop at their start
   for as long as the read waits), so a parent that serves requests on its
   input and runs a program for one waits for it for ever. So once this
   process has read its own standard input, and it is a pipe, a child that
   would have shared it (stdin not given, stdout or stderr given) gets the
   null device instead. Its own input is the parent's, read by the parent,
   which on a Mac it would have had to race the parent for. A process that
   has not read its standard input lets its children share it, as before.
5. Open files. A file that open or os.open has open can be renamed, replaced
   and removed by anybody, and os.rename replaces a file that is there.
   os.open's descriptors change no line ends.
6. fcntl, with flock, and lockf for a whole file. The locks are those of the
   app's flock: each excludes the other. A lock ends with its descriptor or
   with the process that took it; a child given the descriptor does not hold
   it, where a Mac's does. What else a Mac's fcntl has is absent.
7. Signals and groups. signal.SIGKILL is there. A process is ended by os.kill,
   Popen.terminate and Popen.kill as the app's kill ends one, so the app and
   Popen.returncode know the signal (-15, -9). Another process can neither
   catch nor ignore it, and SIGINT, SIGKILL and SIGTERM are all there are;
   os.kill(pid, 0) asks whether a process is there. A child that gets a group
   of its own (start_new_session, process_group) is started in a job object,
   which what it starts is in too, and os.killpg ends all of it; os.getpgid
   knows those groups. Groups that this process did not make cannot be named,
   and a new session is no more than its group. A program that only stands for
   another (Git's bin/sh.exe for its usr/bin/bash.exe) is ended with it by
   Popen. A shell is given the kill the launcher gives one (MacShell.swift).

What cannot be done here stays absent, os.fork and os.setsid with it. Nothing
else changes. Then the next sitecustomize on sys.path runs, if there
is one, as it would have without this one.
"""
import builtins
import functools
import io
import ntpath
import os
import re
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))

# A Mac's shared temporary folder at the front of a path, followed by a separator or the end.
_TEMPORARY = re.compile(r"[/\\](?:private[/\\])?(?:var[/\\])?tmp(?=[/\\]|\Z)")
# In a text, by the launcher's rule (WinSwiftUI's _wsuWin32Text): a path in a Mac app's form at the start
# or after whitespace, a quote, =, a comma, an opening bracket or a colon; a path in a Mac's /tmp at the
# start or directly after = and nowhere else.
_BEFORE = r"""(?<![^ \t\n\v\f\r"'=,(\[{:])"""
_BEFORE_TEMPORARY = r"(?<![^=])"
_SLASH = r"(?:\\/|/)"
_EMBEDDED_DRIVE = re.compile(_BEFORE + _SLASH + r"([A-Za-z]):(\\/|/|\\|\Z)")
_EMBEDDED_TEMPORARY = re.compile(
    _BEFORE_TEMPORARY + _SLASH + r"(?:private" + _SLASH + r")?(?:var" + _SLASH + r")?tmp(?=[/\\ \t\n\v\f\r\"',;:)\]}]|\Z)")


def _temporary_folder():
    """The folder a Mac's /tmp is: WSU_TMP, which the launcher sets; else this process's temporary folder."""
    folder = os.environ.get("WSU_TMP") or os.environ.get("TMP") or os.environ.get("TEMP") or ""
    folder = folder.replace("\\", "/")
    while len(folder) > 3 and folder.endswith("/"):
        folder = folder[:-1]
    return folder


def native(text):
    """A path in a Mac app's form, or in a Mac's /tmp, as the path it names here; any other text as it is."""
    if (len(text) >= 3 and text[0] == "/" and text[2] == ":" and text[1].isascii() and text[1].isalpha()
            and (len(text) == 3 or text[3] in "/\\")):
        return text[1:] + ("/" if len(text) == 3 else "")
    match = _TEMPORARY.match(text)
    if match:
        folder = _temporary_folder()
        if folder:
            rest = text[match.end():]
            return (folder[:-1] if folder.endswith("/") and rest else folder) + rest
    return text


def mac(text):
    """A path Windows' Python made, as a Mac app writes it: its slashes, and /C:/Users/me/... for a drive's path."""
    text = text.replace("\\", "/")
    return "/" + text if re.match(r"[A-Za-z]:(?:/|\Z)", text) else text


def windows_text(text):
    """A text a Windows program is given, with every path in a Mac app's form or in /tmp in it in Windows' form."""
    text = _EMBEDDED_TEMPORARY.sub(lambda match: _temporary_folder(), text)
    return _EMBEDDED_DRIVE.sub(lambda match: match.group(1) + ":" + (match.group(2) or "/"), text)


def _path(value):
    """A path argument with native applied, in the type it came in; a descriptor or anything else as it is."""
    if isinstance(value, str):
        return native(value)
    if isinstance(value, bytes):
        text = os.fsdecode(value)
        changed = native(text)
        return value if changed == text else os.fsencode(changed)
    if isinstance(value, os.PathLike):
        raw = os.fspath(value)
        changed = _path(raw)
        return value if changed == raw else changed
    return value


def _name_as_given(error, *given):
    """Has an error about a path name it as the program did, where it names the path in Windows' form."""
    for name in ("filename", "filename2"):
        value = getattr(error, name)
        for path in given:
            if isinstance(path, (str, os.PathLike)) and isinstance(value, str) and value == os.fspath(_path(path)):
                setattr(error, name, path if isinstance(path, str) else mac(value))
                break


def _taking_paths(function, count):
    @functools.wraps(function)
    def call(*args, **kwargs):
        given = [*args[:count], *(kwargs[key] for key in ("path", "src", "dst") if key in kwargs)]
        args = (*map(_path, args[:count]), *args[count:])
        for key in ("path", "src", "dst"):
            if key in kwargs:
                kwargs[key] = _path(kwargs[key])
        try:
            return function(*args, **kwargs)
        except OSError as error:
            _name_as_given(error, *given)
            raise
    return call


def _install_given_paths():
    """The paths that Python makes up itself, in the app's form (1.)."""
    import importlib
    import pathlib
    import posixpath
    folder = os.getcwd

    @functools.wraps(folder)
    def getcwd():
        return mac(folder())

    os.getcwd = getcwd

    def is_mac(path):
        return isinstance(path, str) and native(path) != path

    def is_relative(path):
        return isinstance(path, str) and "\\" not in path and not path.startswith("/") and not ntpath.splitdrive(path)[0]

    full = ntpath.abspath   # Windows' own

    def giving(name, mac_result):
        function = getattr(ntpath, name)

        @functools.wraps(function)
        def call(*args, **kwargs):
            return mac_result(function, *args, **kwargs)
        setattr(ntpath, name, call)

    def common(function, paths):
        paths = [os.fspath(path) for path in paths]
        return posixpath.commonpath(map(mac, paths)) if any(map(is_mac, paths)) else function(paths)

    def join(function, path, *paths):
        if any(is_mac(part) for part in (path, *paths)):
            return posixpath.join(*(mac(os.fspath(part)) for part in (path, *paths)))
        return function(path, *paths)

    def absolute(function, path):
        return posixpath.normpath(path) if is_mac(path) else mac(function(path)) if is_relative(path) else function(path)

    def real(function, path, **options):
        path = os.fspath(path)
        # The original makes a relative path absolute with os.getcwd(), which is a Mac's now.
        found = function(full(native(path)) if isinstance(path, str) else path, **options)
        return mac(found) if is_mac(path) or is_relative(path) else found

    def relative(function, path, start=None):
        path, start = os.fspath(path), os.fspath(start or (os.curdir if isinstance(path, str) else b"."))
        if not isinstance(path, str):
            return function(path, start)
        found = function(full(native(path)), full(native(start)))
        return mac(found) if is_mac(path) or is_mac(start) or is_relative(path) else found

    giving("join", join)
    giving("commonpath", common)
    giving("normpath", lambda function, path: posixpath.normpath(path) if is_mac(path) else function(path))
    giving("abspath", absolute)
    giving("realpath", real)
    giving("relpath", relative)

    written, addressed = pathlib.PurePath.__str__, pathlib.PurePath.as_uri

    def __str__(self):
        text = native(written(self)).replace("/", "\\")
        # pathlib takes its own paths apart as Windows', and gives them to the system as they are.
        inside = sys._getframe(1).f_globals.get("__name__", "").partition(".")[0] == "pathlib"
        return text if inside else mac(text)

    def as_posix(self):
        return mac(os.fspath(self))

    def as_uri(self):
        from urllib.parse import quote
        text = as_posix(self)
        return "file://" + quote(text, safe="/:") if is_mac(text) else addressed(self)

    pathlib.PureWindowsPath.__str__ = __str__
    pathlib.PureWindowsPath.as_posix = as_posix
    pathlib.PureWindowsPath.as_uri = as_uri

    def finder(entry):
        """A folder in a Mac app's form on sys.path, as the folder it is."""
        if not is_mac(entry):
            raise ImportError
        for hook in sys.path_hooks:
            if hook is not finder:
                try:
                    return hook(native(entry))
                except ImportError:
                    pass
        raise ImportError

    sys.path_hooks.append(finder)


def _install_paths():
    for count, table in ((1, {os: ("access", "chdir", "chmod", "listdir", "lstat", "makedirs", "mkdir", "open",
                                   "remove", "removedirs", "rmdir", "scandir", "startfile", "stat", "truncate",
                                   "unlink", "utime"),
                              ntpath: ("abspath", "exists", "getatime", "getctime", "getmtime", "getsize", "isdir",
                                       "isfile", "islink", "ismount", "lexists", "realpath")}),
                         (2, {os: ("link", "rename", "replace", "symlink"), ntpath: ("samefile",)})):
        for module, names in table.items():
            for name in names:
                function = getattr(module, name, None)
                if function is not None:
                    setattr(module, name, _taking_paths(function, count))
    io.open_code = _taking_paths(io.open_code, 1)

    if sys.version_info >= (3, 12):
        import pathlib
        initialize = pathlib.PurePath.__init__

        def __init__(self, *args):
            initialize(self, *(native(arg) if isinstance(arg, str) else arg for arg in args))

        pathlib.PureWindowsPath.__init__ = __init__


_ACCESS = {os.O_RDONLY: 0x80000000, os.O_WRONLY: 0x40000000, os.O_RDWR: 0xC0000000}   # GENERIC_READ, GENERIC_WRITE
# What a Mac's program can ask of os.open here; the C runtime's own flags are left to it.
_MAC_FLAGS = (os.O_RDONLY | os.O_WRONLY | os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_TRUNC
              | os.O_BINARY | os.O_NOINHERIT)


def _open_shared(path, flags, mode=0o777):
    """os.open of a file that can be renamed and removed while it is open (5.)."""
    import _winapi
    import msvcrt
    create, exclusive, truncate = flags & os.O_CREAT, flags & os.O_EXCL, flags & os.O_TRUNC
    # CREATE_NEW, CREATE_ALWAYS, OPEN_ALWAYS, TRUNCATE_EXISTING, OPEN_EXISTING
    disposition = 1 if create and exclusive else 2 if create and truncate else 4 if create else 5 if truncate else 3
    try:
        handle = _winapi.CreateFile(
            os.fsdecode(path), _ACCESS[flags & 3], 0x7,   # FILE_SHARE_READ, WRITE and DELETE
            _winapi.NULL, disposition, 0x80 if mode & 0o200 or not create else 0x1,   # FILE_ATTRIBUTE_NORMAL, READONLY
            _winapi.NULL)
    except OSError as error:
        raise OSError(error.errno, os.strerror(error.errno), path) from None
    try:
        return msvcrt.open_osfhandle(handle, flags & os.O_APPEND | os.O_NOINHERIT)
    except BaseException:
        _winapi.CloseHandle(handle)
        raise


@functools.cache
def _kernel32():
    """kernel32, with the types of what is called in it. Made on first use: most programs need none of it."""
    import ctypes
    from ctypes import wintypes
    library = ctypes.WinDLL("kernel32", use_last_error=True)
    handle, number, pointer = wintypes.HANDLE, wintypes.DWORD, wintypes.LPVOID
    for name, result, arguments in (
            ("AssignProcessToJobObject", wintypes.BOOL, (handle, handle)),
            ("CloseHandle", wintypes.BOOL, (handle,)),
            ("CreateToolhelp32Snapshot", handle, (number, number)),
            ("CreateJobObjectW", handle, (pointer, wintypes.LPCWSTR)),
            ("GetFileInformationByHandle", wintypes.BOOL, (handle, pointer)),
            ("GetFileInformationByHandleEx", wintypes.BOOL, (handle, ctypes.c_int, pointer, number)),
            ("GetProcessTimes", wintypes.BOOL, (handle, pointer, pointer, pointer, pointer)),
            ("IsProcessInJob", wintypes.BOOL, (handle, handle, pointer)),
            ("LockFileEx", wintypes.BOOL, (handle, number, number, number, number, pointer)),
            ("OpenEventW", handle, (number, wintypes.BOOL, wintypes.LPCWSTR)),
            ("OpenProcess", handle, (number, wintypes.BOOL, number)),
            ("Process32FirstW", wintypes.BOOL, (handle, pointer)),
            ("Process32NextW", wintypes.BOOL, (handle, pointer)),
            ("QueryFullProcessImageNameW", wintypes.BOOL, (handle, number, wintypes.LPWSTR, pointer)),
            ("QueryInformationJobObject", wintypes.BOOL, (handle, ctypes.c_int, pointer, number, pointer)),
            ("ResumeThread", number, (handle,)),
            ("SetFileInformationByHandle", wintypes.BOOL, (handle, ctypes.c_int, pointer, number)),
            ("TerminateJobObject", wintypes.BOOL, (handle, wintypes.UINT)),
            ("TerminateProcess", wintypes.BOOL, (handle, wintypes.UINT)),
            ("UnlockFileEx", wintypes.BOOL, (handle, number, number, number, pointer)),
            ("WaitForSingleObject", number, (handle, number))):
        function = getattr(library, name)
        function.restype, function.argtypes = result, arguments
    return library


def _replace_open(src, dst):
    """Renames a file to the name of one that is open, as rename(2) does; False if that cannot be done."""
    import ctypes
    import _winapi
    name = native(os.path.abspath(os.fsdecode(dst))).encode("utf-16-le")
    information = ctypes.create_string_buffer(20 + len(name) + 2)   # FILE_RENAME_INFO
    # FILE_RENAME_FLAG_REPLACE_IF_EXISTS and FILE_RENAME_FLAG_POSIX_SEMANTICS
    information[:4], information[16:20], information[20:20 + len(name)] = (
        (3).to_bytes(4, "little"), len(name).to_bytes(4, "little"), name)
    try:
        # DELETE; FILE_FLAG_BACKUP_SEMANTICS and FILE_FLAG_OPEN_REPARSE_POINT: a link itself is renamed.
        handle = _winapi.CreateFile(os.fsdecode(src), 0x00010000, 0x7, _winapi.NULL, 3, 0x02200000, _winapi.NULL)
    except OSError:
        return False
    try:
        return bool(_kernel32().SetFileInformationByHandle(handle, 22, information, len(information)))   # FileRenameInfoEx
    finally:
        _winapi.CloseHandle(handle)


def _install_files():
    opened = os.open

    @functools.wraps(opened)
    def open(path, flags, mode=0o777, *, dir_fd=None):
        if dir_fd is not None or flags & ~_MAC_FLAGS or flags & 3 not in _ACCESS or not isinstance(path, (str, bytes, os.PathLike)):
            return opened(path, flags, mode, dir_fd=dir_fd)
        return _open_shared(path, flags, mode)

    os.open = open
    replaced = os.replace

    @functools.wraps(replaced)
    def replace(src, dst, *, src_dir_fd=None, dst_dir_fd=None):
        try:
            return replaced(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)
        except PermissionError:
            # Windows' own call refuses to replace a file that is open, however it was opened.
            if not _replace_open(src, dst):
                raise

    os.rename = os.replace = replace


def _install_text():
    opened = io.open

    @functools.wraps(opened)
    def open(file, mode="r", buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None):
        if newline is None and isinstance(mode, str) and "b" not in mode and any(flag in mode for flag in "wax+"):
            newline = ""
        if opener is None and closefd and isinstance(file, (str, bytes, os.PathLike)):
            opener = _open_shared
        try:
            return opened(_path(file), mode, buffering, encoding, errors, newline, closefd, opener)
        except OSError as error:
            _name_as_given(error, file)
            raise

    builtins.open = io.open = open
    for stream in (sys.stdout, sys.stderr):
        if stream is not None and hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(newline="")
            except (AttributeError, OSError, ValueError, io.UnsupportedOperation):
                pass


class _WatchedInput(io.RawIOBase):
    """Standard input, as it was, noting that it has been read (4.)."""

    read_from = False

    def __init__(self, raw):
        super().__init__()
        self._raw = raw

    def readable(self):
        return True

    def readinto(self, buffer):
        _WatchedInput.read_from = True
        return self._raw.readinto(buffer)

    def fileno(self):
        return self._raw.fileno()

    def isatty(self):
        return self._raw.isatty()

    def close(self):
        try:
            self._raw.close()
        finally:
            super().close()


def _install_input():
    """Standard input, if it is a pipe, read through _WatchedInput."""
    stream = sys.stdin
    try:
        import _winapi
        import msvcrt
        raw = stream.buffer.raw
        if _winapi.GetFileType(msvcrt.get_osfhandle(raw.fileno())) != 3:   # FILE_TYPE_PIPE
            return
    except (AttributeError, OSError, ValueError, ImportError):
        return
    sys.stdin = io.TextIOWrapper(io.BufferedReader(_WatchedInput(raw)), encoding=stream.encoding, errors=stream.errors,
                                 line_buffering=stream.line_buffering)


# What the launcher gives a shell that stands for a Mac's sh, and why: WinSwiftUI's MacShell.swift.
_SHELL_KILL = "\#(MacShell.variable)", r'''\#(MacShell.kill)'''
_SHELL_SCRIPT = r'''\#(MacShell.script)'''


def _install_programs():
    # In this process's own environment, not in os.environ: for a shell that inherits it.
    os.putenv(*_SHELL_KILL)
    table = {}
    for entry in os.environ.get("WSU_VIRTUAL_EXECUTABLES", "").split(";"):
        name, equals, target = entry.partition("=")
        name, target = name.strip(), target.strip()
        if equals and name.startswith("/") and target:
            table[name] = target.replace("/", "\\")
    import inspect
    import subprocess
    execute = subprocess.Popen._execute_child
    signature = inspect.signature(execute)

    def program(name):
        if isinstance(name, str):
            return table.get(name) or windows_text(name)
        return name

    def shell_command(command, folder):
        """A shell's command line, its script read as the launcher has a shell read one (MacShell.swift)."""
        for index, argument in enumerate(command[1:], 1):
            if isinstance(argument, os.PathLike):
                argument = os.fspath(argument)
            if not isinstance(argument, str) or argument[:1] in "-+" and not re.fullmatch(r"[-+][abefhkmnptuvxBCEHPT]+", argument):
                break
            if argument[:1] not in "-+":
                try:
                    with io.open(os.path.join(folder or "", argument), encoding="utf-8", errors="surrogateescape") as script:
                        holds = _EMBEDDED_DRIVE.search(script.read())
                except OSError:
                    break
                command[index] = argument.replace("\\", "/")
                return command[:index] + ["-c", _SHELL_SCRIPT] + command[index:] if holds else command
        return command

    @functools.wraps(execute)
    def _execute_child(*args, **kwargs):
        bound = signature.bind(*args, **kwargs)
        values = bound.arguments
        target = None   # the program the table gives, if it gives this one
        if not values.get("shell"):
            command = values.get("args")
            named = values.get("executable") or (command if isinstance(command, str) else None)
            if isinstance(command, str):
                values["args"] = table.get(command, command)
            elif command is not None and not isinstance(command, bytes):
                command = list(command)
                if command:
                    named = named or command[0]
                    command[0] = program(os.fspath(command[0]) if isinstance(command[0], os.PathLike) else command[0])
                    command[1:] = [windows_text(argument) if isinstance(argument, str) else argument
                                   for argument in command[1:]]
                values["args"] = command
            if values.get("executable") is not None:
                values["executable"] = program(os.fspath(values["executable"]))
            target = table.get(os.fspath(named)) if named else None
        if values.get("cwd") is not None:
            values["cwd"] = _path(values["cwd"])
        is_shell = bool(target) and os.path.basename(target).lower() in ("sh.exe", "bash.exe")
        if is_shell and isinstance(values.get("args"), list):
            values["args"] = shell_command(values["args"], values.get("cwd"))
        given = values.get("env")
        environment = {name: windows_text(value) if isinstance(value, str) and str(name).upper() != "PATH" else value
                       for name, value in (os.environ if given is None else given).items()}
        # A child that is given no environment inherits this process's, the shell's function with it.
        if given is not None or environment != dict(os.environ):
            if is_shell or given is None:
                # os.environ's names are in capitals, this one among them if this process was given it.
                environment = {name: value for name, value in environment.items() if str(name).upper() != _SHELL_KILL[0].upper()}
                environment[_SHELL_KILL[0]] = _SHELL_KILL[1]
            values["env"] = environment
        values["self"]._wsu_program = target
        return execute(*bound.args, **bound.kwargs)

    subprocess.Popen._execute_child = _execute_child

    initialize = subprocess.Popen.__init__
    construction = inspect.signature(initialize)

    @functools.wraps(initialize)
    def __init__(*args, **kwargs):
        bound = construction.bind(*args, **kwargs)
        values = bound.arguments
        # The child would share this process's standard input (4.).
        if (_WatchedInput.read_from and values.get("stdin") is None
                and (values.get("stdout") is not None or values.get("stderr") is not None)):
            values["stdin"] = subprocess.DEVNULL
        initialize(*bound.args, **bound.kwargs)

    subprocess.Popen.__init__ = __init__


def _define_fcntl(module):
    """What fcntl has here (6.)."""
    import ctypes
    import errno
    import msvcrt
    import stat
    import time
    kernel32 = _kernel32()
    LOCK_SH, LOCK_EX, LOCK_NB, LOCK_UN = 1, 2, 4, 8

    def place():
        """An OVERLAPPED that names the byte a lock is: WinSwiftUI's Sources/Darwin/Locks.swift, OpenFile.lockOffset."""
        return ctypes.byref((ctypes.c_uint64 * 4)(0, 0, 0x7FFFFFFF00000000, 0))

    def markers(handle):
        """The names of the kernel objects by which a lock left with a child is known, exclusive and shared."""
        wide, narrow = (ctypes.c_uint64 * 3)(), (ctypes.c_uint32 * 13)()   # FILE_ID_INFO, BY_HANDLE_FILE_INFORMATION
        if kernel32.GetFileInformationByHandleEx(handle, 18, wide, ctypes.sizeof(wide)):   # FileIdInfo
            volume, number = wide[0], f"{wide[2]:016x}{wide[1]:016x}"
        elif kernel32.GetFileInformationByHandle(handle, narrow):
            volume, number = narrow[7], f"{narrow[11]:08x}{narrow[12]:08x}"
        else:
            raise ctypes.WinError(ctypes.get_last_error())
        # A file system that numbers no files leaves them no names.
        return [f"Global\\WSU.flock.{volume:x}.{number}.{kind}" for kind in ("exclusive", "shared") if number.strip("0")]

    def marked(name):
        marker = kernel32.OpenEventW(0x00100000, False, name)   # SYNCHRONIZE
        if marker:
            kernel32.CloseHandle(marker)
        return bool(marker) or ctypes.get_last_error() != 2   # ERROR_FILE_NOT_FOUND

    def take(handle, kind, wait):
        flags = (2 if kind == LOCK_EX else 0) | (0 if wait else 1)   # LOCKFILE_EXCLUSIVE_LOCK, LOCKFILE_FAIL_IMMEDIATELY
        if not kernel32.LockFileEx(handle, flags, 0, 1, 0, place()):
            code = ctypes.get_last_error()
            if code in (33, 997):   # ERROR_LOCK_VIOLATION, ERROR_IO_PENDING
                return False
            raise ctypes.WinError(code)
        # The byte is ours, so a marker that is there is a lock its taker left with a child.
        if any(marked(name) for name in markers(handle)[:2 if kind == LOCK_EX else 1]):
            kernel32.UnlockFileEx(handle, 0, 1, 0, place())
            return False
        return True

    def flock(fd, operation):
        """flock(2), which shares its locks with the app's."""
        descriptor = fd if isinstance(fd, int) else fd.fileno()
        kind, wait = operation & ~LOCK_NB, not operation & LOCK_NB
        if kind not in (LOCK_SH, LOCK_EX, LOCK_UN):
            raise OSError(errno.EINVAL, os.strerror(errno.EINVAL))
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise OSError(errno.ENOTSUP, os.strerror(errno.ENOTSUP))
        handle = msvcrt.get_osfhandle(descriptor)
        # A lock held through the descriptor is let go of before another is taken, as with BSD's flock.
        kernel32.UnlockFileEx(handle, 0, 1, 0, place())
        pause = 0.001
        while kind != LOCK_UN and not take(handle, kind, wait):
            if not wait:
                raise BlockingIOError(errno.EAGAIN, os.strerror(errno.EAGAIN))
            # The end of a marker cannot be waited for, so it is looked for again.
            time.sleep(pause)
            pause = min(pause * 1.1, 0.01)

    def lockf(fd, cmd, len=0, start=0, whence=0):
        """A lock on the whole file, which is flock's: on a Mac the two exclude each other. No lock on a part of one."""
        if len or start or whence:
            raise OSError(errno.ENOTSUP, os.strerror(errno.ENOTSUP))
        flock(fd, cmd)

    module.__doc__ = "What a Mac's fcntl has that is true on Windows."
    module.LOCK_SH, module.LOCK_EX, module.LOCK_NB, module.LOCK_UN = LOCK_SH, LOCK_EX, LOCK_NB, LOCK_UN
    module.flock, module.lockf = flock, lockf


class _FcntlFinder:
    """Makes fcntl when it is first imported."""

    @classmethod
    def find_spec(cls, name, path=None, target=None):
        return type(os.__spec__)(name, cls) if name == "fcntl" else None

    @staticmethod
    def create_module(spec):
        return None

    exec_module = staticmethod(_define_fcntl)


# How the launcher and the app's kill end a process with a signal, and how the app knows that it was ended so.
_ENDED = 0xC0000000


def _install_signals():
    import errno
    import inspect
    import signal
    import subprocess
    import threading
    import _winapi

    if not hasattr(signal, "SIGKILL"):
        kill_signal = int.__new__(signal.Signals, 9)
        kill_signal._name_, kill_signal._value_ = "SIGKILL", 9
        signal.Signals._member_map_["SIGKILL"] = signal.Signals._value2member_map_[9] = kill_signal
        signal.Signals._member_names_.append("SIGKILL")
        signal.SIGKILL = kill_signal
    ending = (signal.SIGINT, signal.SIGKILL, signal.SIGTERM)
    groups = {}   # the number of a group this process made -> its job
    starting = threading.local()

    def failure(code, number=None):
        import ctypes
        return ctypes.WinError(number) if code is None else OSError(code, os.strerror(code))

    def checked(number):
        number = int(number)
        if number and number not in ending:
            raise failure(errno.EINVAL)
        return number

    def members(job):
        """The number of processes in a job that have not ended."""
        import ctypes
        counts = (ctypes.c_uint32 * 12)()   # JOBOBJECT_BASIC_ACCOUNTING_INFORMATION; ActiveProcesses is the eleventh
        if not _kernel32().QueryInformationJobObject(job, 1, counts, ctypes.sizeof(counts), None):
            raise failure(None, ctypes.get_last_error())
        return counts[10]

    def group_job(pgid):
        """The job of a group this process made; ProcessLookupError if nothing of it is left."""
        job = groups.get(pgid)
        if job is not None and not members(job):
            _kernel32().CloseHandle(groups.pop(pgid))
            job = None
        if job is None:
            raise failure(errno.ESRCH)
        return job

    def killpg(pgid, signalnum, /):
        """killpg(2), for a group that this process made with start_new_session or process_group."""
        number = checked(signalnum)
        job = group_job(pgid)
        if number and not _kernel32().TerminateJobObject(job, _ENDED | number):
            import ctypes
            raise failure(None, ctypes.get_last_error())

    def process(pid):
        """A handle on a process that is there, to end it or wait for it."""
        import ctypes
        handle = _kernel32().OpenProcess(0x00101001, False, pid)   # SYNCHRONIZE, QUERY_LIMITED_INFORMATION, TERMINATE
        if not handle:
            # ERROR_INVALID_PARAMETER: no process has the number.
            raise failure(errno.ESRCH if ctypes.get_last_error() == 87 else errno.EPERM)
        if not _kernel32().WaitForSingleObject(handle, 0):
            _kernel32().CloseHandle(handle)
            raise failure(errno.ESRCH)
        return handle

    def kill(pid, signal_, /):
        """kill(2). Another process is ended and can neither catch the signal nor ignore it."""
        number = checked(signal_)
        if pid < -1:
            return killpg(-pid, number)
        if pid <= 0:
            raise failure(errno.ENOTSUP)
        if pid == os.getpid() and number and number != 9 and signal.getsignal(number) != signal.SIG_DFL:
            return signal.raise_signal(number)
        handle = process(pid)
        try:
            if number:
                _winapi.TerminateProcess(handle, _ENDED | number)
        finally:
            _kernel32().CloseHandle(handle)

    def getpgid(pid, /):
        """getpgid(2), for a process of a group that this process made. Windows knows no other groups."""
        handle = process(pid or os.getpid())
        try:
            import ctypes
            for pgid, job in groups.items():
                inside = ctypes.c_int()
                if _kernel32().IsProcessInJob(handle, job, ctypes.byref(inside)) and inside.value:
                    return pgid
        finally:
            _kernel32().CloseHandle(handle)
        raise failure(errno.ENOTSUP)

    os.kill, os.killpg, os.getpgid = kill, killpg, getpgid

    class Starting:
        """subprocess's _winapi, which starts a child that is to be in a group of its own in that group's job."""

        def __getattr__(self, name):
            return getattr(_winapi, name)

        @staticmethod
        def CreateProcess(executable, arguments, process, thread, inherit, flags, *rest):
            group = getattr(starting, "group", None)
            if group is None:
                return _winapi.CreateProcess(executable, arguments, process, thread, inherit, flags, *rest)
            import ctypes
            kernel32 = _kernel32()
            for pgid in [pgid for pgid, job in groups.items() if not members(job)]:
                kernel32.CloseHandle(groups.pop(pgid))
            job = kernel32.CreateJobObjectW(None, None) if group == 0 else groups.get(group)
            if not job:
                raise failure(None, ctypes.get_last_error()) if group == 0 else failure(errno.EPERM)
            try:
                # CREATE_SUSPENDED: it starts nothing before it is in the job.
                child, first, pid, tid = _winapi.CreateProcess(
                    executable, arguments, process, thread, inherit, flags | 0x4, *rest)
            except BaseException:
                if group == 0:
                    kernel32.CloseHandle(job)
                raise
            if not kernel32.AssignProcessToJobObject(job, child) or kernel32.ResumeThread(first) == 0xFFFFFFFF:
                code = ctypes.get_last_error()
                _winapi.TerminateProcess(child, _ENDED | 9)
                for handle in (child, first) if group else (child, first, job):
                    kernel32.CloseHandle(handle)
                raise failure(None, code)
            groups[group or pid] = job
            return child, first, pid, tid

    subprocess._winapi = Starting()
    Popen = subprocess.Popen
    execute = Popen._execute_child
    signature = inspect.signature(execute)

    @functools.wraps(execute)
    def _execute_child(*args, **kwargs):
        values = signature.bind(*args, **kwargs).arguments
        number = values.get("unused_process_group", -1)
        starting.group = 0 if values.get("unused_start_new_session") else number if number >= 0 else None
        try:
            return execute(*args, **kwargs)
        finally:
            starting.group = None

    def created(handle):
        """When a process was created, in the system's units; 0 if the system does not say."""
        import ctypes
        times = (ctypes.c_uint64 * 4)()
        _kernel32().GetProcessTimes(handle, *(ctypes.byref(times, 8 * index) for index in range(4)))
        return times[0]

    def stood_for(child, pid, program):
        """Handles on the program that `program`, running as `child`, only stands for.

        Git's bin\\sh.exe starts usr\\bin\\bash.exe and waits for it. To whoever started it the two are one process.
        """
        import ctypes
        kernel32 = _kernel32()
        real = os.path.normpath(os.path.normcase(os.path.join(os.path.dirname(program), "..", "usr", "bin")))

        class Entry(ctypes.Structure):   # PROCESSENTRY32W
            _fields_ = [("size", ctypes.c_uint32), ("usage", ctypes.c_uint32), ("pid", ctypes.c_uint32),
                        ("heap", ctypes.c_size_t), ("module", ctypes.c_uint32), ("threads", ctypes.c_uint32),
                        ("parent", ctypes.c_uint32), ("priority", ctypes.c_int32), ("flags", ctypes.c_uint32),
                        ("name", ctypes.c_wchar * 260)]

        entry = Entry(size=ctypes.sizeof(Entry))
        snapshot = kernel32.CreateToolhelp32Snapshot(2, 0)   # TH32CS_SNAPPROCESS
        found = []
        more = kernel32.Process32FirstW(snapshot, ctypes.byref(entry))
        while more:
            if entry.parent == pid:
                handle = kernel32.OpenProcess(0x00101001, False, entry.pid)
                image, size = ctypes.create_unicode_buffer(32768), ctypes.c_uint32(32768)
                if (handle and kernel32.QueryFullProcessImageNameW(handle, 0, image, ctypes.byref(size))
                        and os.path.dirname(os.path.normpath(os.path.normcase(image.value))) == real
                        # An older process is the child of whoever had the number before.
                        and created(handle) >= created(child) > 0):
                    found.append(handle)
                elif handle:
                    kernel32.CloseHandle(handle)
            more = kernel32.Process32NextW(snapshot, ctypes.byref(entry))
        kernel32.CloseHandle(snapshot)
        return found

    def send_signal(self, sig):
        """Send a signal to the process."""
        number = checked(sig)
        if self.poll() is None and number:
            try:
                _winapi.TerminateProcess(self._handle, _ENDED | number)
                for handle in stood_for(int(self._handle), self.pid, self._wsu_program) if self._wsu_program else ():
                    _kernel32().TerminateProcess(handle, _ENDED | number)
                    _kernel32().CloseHandle(handle)
            except PermissionError:
                # It is ending already.
                if _winapi.WaitForSingleObject(self._handle, 1000) != _winapi.WAIT_OBJECT_0:
                    raise

    def returned(function):
        @functools.wraps(function)
        def call(self, *args, **kwargs):
            function(self, *args, **kwargs)
            # Ended by a signal: -15, as on a Mac.
            code = self.returncode
            if code is not None and code & 0xFFFFFF00 == _ENDED and code & 0xFF in (2, 9, 15):
                self.returncode = -(code & 0xFF)
            return self.returncode
        return call

    Popen._execute_child = _execute_child
    Popen.send_signal = send_signal
    Popen.terminate = lambda self: self.send_signal(signal.SIGTERM)
    Popen.kill = lambda self: self.send_signal(signal.SIGKILL)
    Popen._internal_poll = returned(Popen._internal_poll)
    Popen._wait = returned(Popen._wait)


def _chain():
    """The next sitecustomize on sys.path, as Python would have run it without this one."""
    import importlib.machinery
    import importlib.util
    here = os.path.normcase(_HERE)
    rest = [entry for entry in sys.path if os.path.normcase(os.path.abspath(entry or os.curdir)) != here]
    spec = importlib.machinery.PathFinder.find_spec("sitecustomize", rest)
    if spec is None or spec.loader is None:
        return
    module = importlib.util.module_from_spec(spec)
    sys.modules["sitecustomize"] = module
    spec.loader.exec_module(module)


_install_files()
_install_paths()
_install_given_paths()
_install_text()
_install_input()
_install_programs()
_install_signals()
sys.meta_path.append(_FcntlFinder)
_chain()
"""#
}
