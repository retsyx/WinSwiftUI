// A Mac's python3, for a test environment's `/usr/bin/python3`:
// Docs/process-and-sandbox.md, "A Mac's Python".
//
// `WSU_VIRTUAL_EXECUTABLES` lets a test environment map a Mac program to a
// Windows one, `/usr/bin/python3=C:\...\python.exe` among them. Mac programs
// that run such a Python, LAD's tests' fake agents among them, rely on its
// being a Unix Python: it opens `/...` paths, and it writes `\n`. Windows'
// Python cannot open a path in a Mac app's form (`/C:/...`: EINVAL) or in a
// Mac's `/tmp` (`\tmp` at the root of the drive), and writes `\r\n` in text
// mode. So when the launcher starts a Python interpreter for a Mac path that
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
Python, and Mac programs, test fixtures among them, rely on three ways in
which it differs from Windows' Python. This makes them as on a Mac:

1. Paths. Python's file functions take a path in a Mac app's form,
   /C:/Users/me/..., as the drive path it names, and a path in a Mac's shared
   temporary folder, /tmp/... (or /private/tmp, /var/tmp, /private/var/tmp), as
   the same path in the folder WSU_TMP names, which is the app's /tmp. Only a
   path that is wholly in one of those forms is read differently: read
   Windows' way it names nothing. That is open and io.open, the os functions
   that reach a file by its path, os.path's queries, and pathlib, whose
   Path("/C:/x") is Path("C:/x").
2. Line ends. A file opened in text mode for writing, and standard output and
   error, write "\n" as it is written, where Windows' Python writes "\r\n".
   Reading is as before: universal newlines, as on a Mac.
3. Programs. A program started through subprocess whose name is a Mac path
   that WSU_VIRTUAL_EXECUTABLES names (/bin/sh, /bin/sleep) is the program the
   table names, as for the app itself; and its arguments and working
   directory reach it as the launcher gives a Windows program the app's: a
   path in a Mac app's form, whole or inside an argument, and a path in /tmp
   that begins an argument or follows an = in it, in Windows' form.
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

Nothing else changes. Then the next sitecustomize on sys.path runs, if there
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


def _taking_paths(function, count):
    @functools.wraps(function)
    def call(*args, **kwargs):
        if args:
            args = tuple(_path(arg) if index < count else arg for index, arg in enumerate(args))
        for key in ("path", "src", "dst"):
            if key in kwargs:
                kwargs[key] = _path(kwargs[key])
        return function(*args, **kwargs)
    return call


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

    if sys.version_info >= (3, 12):
        import pathlib
        initialize = pathlib.PurePath.__init__

        def __init__(self, *args):
            initialize(self, *(native(arg) if isinstance(arg, str) else arg for arg in args))

        pathlib.PureWindowsPath.__init__ = __init__


def _install_text():
    opened = io.open

    @functools.wraps(opened)
    def open(file, mode="r", buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None):
        if newline is None and isinstance(mode, str) and "b" not in mode and any(flag in mode for flag in "wax+"):
            newline = ""
        return opened(_path(file), mode, buffering, encoding, errors, newline, closefd, opener)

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


def _install_programs():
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

    @functools.wraps(execute)
    def _execute_child(*args, **kwargs):
        bound = signature.bind(*args, **kwargs)
        values = bound.arguments
        if not values.get("shell"):
            command = values.get("args")
            if isinstance(command, str):
                values["args"] = table.get(command, command)
            elif command is not None and not isinstance(command, bytes):
                command = list(command)
                if command:
                    command[0] = program(os.fspath(command[0]) if isinstance(command[0], os.PathLike) else command[0])
                    command[1:] = [windows_text(argument) if isinstance(argument, str) else argument
                                   for argument in command[1:]]
                values["args"] = command
            if values.get("executable") is not None:
                values["executable"] = program(os.fspath(values["executable"]))
        if values.get("cwd") is not None:
            values["cwd"] = _path(values["cwd"])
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


_install_paths()
_install_text()
_install_input()
_install_programs()
_chain()
"""#
}
