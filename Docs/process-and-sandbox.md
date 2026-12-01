# Starting processes, and the sandbox: design

This is the design for PLAN.md work package 2.5. It covers how a shimmed app's `Process` launches work on Windows, and how LAD's sandboxed Python worker stays sandboxed. It depends on the descriptor layer (`Docs/darwin-descriptors.md`).

It is security-relevant. LAD runs Python that an AI agent wrote. On macOS that code runs under `sandbox-exec` with no network, no child processes, and file access limited to the Python runtime and one output folder. A Windows port that ran it with the user's full rights would be a serious regression, and an invisible one.

## What LAD does

LAD starts three kinds of process, all through Foundation's `Process`:

| What | How LAD launches it | macOS assumptions |
| --- | --- | --- |
| The CAD worker, for agent-written programs | `/usr/bin/sandbox-exec -D KEY=VALUE … -f script.sb <python> worker.py …` | `sandbox-exec` exists; the profile language; `venv/bin/python` |
| The CAD worker, trusted operations | `<python> worker.py …` | `venv/bin/python` |
| The runtime installer | `/usr/bin/tar -xzf <archive> -C <dir> --no-same-owner` | `tar` at that path |
| Codex or Claude Code | The executable it found, with arguments | Search paths such as `/opt/homebrew/bin`; `PATH` split on `:` |

It also checks `isExecutableFile(atPath:)` on each before launching, sets an explicit environment (`PATH=/usr/bin:/bin`, `HOME`, `TMPDIR`, …), and hands the worker its work through a FIFO path given as an argument.

## A `Process` of the shim's own

`FoundationCompat` declares `Process`, with Foundation's API (`Sources/FoundationCompat/Process.swift`). This belongs to the general layer. Any macOS app that launches processes meets the same differences.

**It replaces Foundation's `Process` and wraps none of it.** Three things have to be decided in the one call that creates a process, and Foundation's `Process` makes that call itself with none of them:

- *Which handles the child inherits.* Foundation creates the child with handle inheritance on and no handle list, so the child gets every inheritable handle in the app. The shim passes an explicit list (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`): the three standard streams, and the markers of `flock` locks held through them. Nothing else reaches a child, sandboxed or not.
- *The lock markers.* A `flock` lock outlives the parent only if its marker handle reaches the child (`Docs/darwin-descriptors.md`, "flock"). When a standard stream is a `FileHandle`, the launch goes through the descriptor layer's `_wsuWithLockHandles` and adds what it yields to the list.
- *The sandbox.* An AppContainer identity and a ban on child processes are attributes of process creation.

What is kept of Foundation is what the app hands in: `Pipe` and `FileHandle` for the standard streams. As on a Mac, the parent's copies of the child's pipe ends are closed once the child has them.

**How it takes Foundation's place.** A type declared in a module that re-exports Foundation wins over Foundation's where the name is called (`Process()`). It does not win where the name is written as a type (`let process: Process`) in a file that also imports Foundation directly, which every app file does: the compiler reports the name as ambiguous. So the standard overlay also declares `typealias Process = FoundationCompat.Process` inside the app's module, where a name wins over every import. (`Docs/toolchain-probe.md` says the first half; the second was found while building this.)

Differences from a Mac that an app can see:

- Windows has no signals. `terminate()` ends the process at once; the process cannot catch it. `interrupt()` does the same: Windows can interrupt only a process that shares the caller's console, which a child started here does not. Both are reported as a Mac reports a signal: `terminationReason` is `.uncaughtSignal` and `terminationStatus` is 15 or 2. The same holds for the Darwin shim's `kill`, and for a process that ends on a fault.
- `waitUntilExit()` blocks the calling thread; it does not run the thread's run loop while it waits.
- `suspend()` and `resume()` are not implemented and trap.
- `.cmd` and `.bat` files are not run: their arguments cannot be passed safely through `cmd.exe`.

### The launch pipeline

When `run()` is called, in this order. Each step is a function in `Sources/FoundationCompat/ProcessLaunch.swift` that can be tested alone.

1. **Virtual executables.** If the executable is one of a small table of macOS system paths, it is replaced.
   - `/usr/bin/tar` becomes the system's `tar.exe`, which accepts the same options LAD uses.
   - `/usr/bin/sandbox-exec` is not replaced by a program: it switches the launch into sandbox mode (next section) and the real command is taken from its arguments.
   - `/usr/bin/env`, `/bin/sh` and the rest are not provided. A launch of any other path that starts at a Mac's root fails with "no such file", as on a Mac without that tool.
   - The environment variable `WSU_VIRTUAL_EXECUTABLES` adds entries for one process tree: `/bin/sh=C:\path\to\sh.exe;/usr/bin/python3=…`. It lets a test environment that has a POSIX shell offer it to tests that launch shell scripts, without the general layer pretending Windows has one. It is passed down to children (an explicit environment included), and it never applies inside a sandboxed launch, where it is also removed from the child's environment.
2. **Executable resolution.**
   - A path with no extension that does not exist, where the same path with `.exe` does, means the latter. This is what makes `venv/bin/python` work.
   - A file that begins with `#!` is run by the interpreter it names, as the kernel does on a Mac, provided the file has an execute permission bit by the descriptor layer's rules. The interpreter is resolved like any executable: through the table, then as a path. For `#!/usr/bin/env name`, unless something stands for `/usr/bin/env`, the name is looked up in the child's `PATH`. Whatever follows the interpreter on the line is passed as one argument, then the script's path.
   - A program must also have an execute bit, and must be a program: a file that is neither is refused as on a Mac.
3. **FIFO arguments.** An argument that is the path of a FIFO made with `mkfifo` is replaced by the pipe's Windows name, since the child cannot open a FIFO by its path (`Docs/darwin-descriptors.md`, last section).
   - **Paths in a Mac app's form.** The app writes absolute paths `/C:/Users/me/…` (`Docs/path-form.md`), and the child is a Windows program, which cannot open them. In every argument, and in every environment value but `PATH`'s (in an explicit environment and in an inherited one, which is then passed explicitly), each such path loses its first slash, whether it is the whole string or embedded in it (`_wsuWin32Text`; `ProcessLaunch.windowsArguments` and `windowsValues`):
     - an occurrence of `/X:` (X one ASCII letter) followed by `/`, `\` or the end of the string, whose `/` is at the start of the string or follows whitespace, `"`, `'`, `=`, `,`, `(`, `[`, `{` or `:`, loses the `/`; at the end of the string `/X:` becomes `X:/`, the drive's root;
     - JSON's escaped slash counts as a slash: `\/X:\/…` after one of those characters loses its `\/`;
     - a `/` after a letter, a digit, another `/` or any other character is left alone, so `file:///C:/x` and `http://host/C:/x` pass unchanged.

     So `/C:/x/request.json` becomes `C:/x/request.json`, `--output=/C:/out` becomes `--output=C:/out`, and a JSON configuration in one argument, `{"command":"/C:/rt/python","args":["/C:/LAD/agent_server.py"]}`, becomes `{"command":"C:/rt/python","args":["C:/LAD/agent_server.py"]}`. Such an occurrence cannot be a Windows path in any other reading: `:` cannot appear in a file name.
4. **Environment.** If the app set an explicit environment, the child gets it, plus what a Windows process cannot run without: `SystemRoot`, and `TEMP` and `TMP` taken from `TMPDIR` when that is set, and `USERPROFILE` from `HOME`. `PATH` is turned back from the form the app was shown (below): entries with a drive become Windows directories, the Mac system directories (`/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`) become the Windows system directory, and other Mac directories (`/opt/homebrew/bin`) are dropped. A `PATH` with nothing left is the Windows system directory.
   - **A Python child and UTF-8.** Every child, with an explicit environment or an inherited one, gets `PYTHONUTF8=1` when the environment does not set `PYTHONUTF8` itself and its locale, as POSIX resolves it (`LC_ALL` if it is set and not empty, else `LC_CTYPE`, else `LANG`), is unset or empty, C, POSIX, or one whose codeset is UTF-8. On a Mac, Python started in the C locale switches itself to UTF-8 (PEP 538 and 540) and in a UTF-8 locale uses UTF-8 anyway; and no locale variable at all is the C locale, which is what a Mac app started from the Finder hands its children. Windows has no locale variables and no such coercion: Python there reads and writes text in the system's code page unless told otherwise. So a Mac app that sets `LC_ALL=C` for its Python child, as LAD does for its worker, or that hands a Python script its own environment with no locale in it, as LAD does for the agents it starts (whose stand-ins in LAD's tests are `#!/usr/bin/python3` scripts), would get text in the code page where it expects UTF-8. A locale that names another codeset (`en_US.ISO8859-1`) is left alone. An inherited environment is then passed as the parent's with that one variable added. The variable means nothing to a child that is not Python.
5. **Launch,** sandboxed or not, with the explicit handle list.

**Zeros.** A Swift string can hold a zero. On a Mac, arguments and environment entries reach the child as C strings and end at their first zero. Here the command line and the environment block are each one buffer, in which a zero would cut off the later arguments or begin a new environment entry. So every argument, environment name and value, and path is cut at its first zero before anything else is done with it (`ProcessLaunch.cString`), and the two encoders apply the same function again.

The same table and the same rules answer `FileManager.isExecutableFile(atPath:)`, which is pinned in the standard overlay, so that an app's check before launching agrees with what launching will do. `/usr/bin/sandbox-exec` is "executable" when this Windows has AppContainers.

### Paths and `PATH` as the app sees them

Every absolute path the app is given is in a Mac app's form, `/C:/Users/me/…`: `URL.path`, the directory lookups, `currentDirectoryPath`, `Bundle`'s paths, `realpath`, `getcwd`, and `Process.launchPath` and `currentDirectoryPath` (`Docs/path-form.md`). So the paths an app hands `Process` (the executable, arguments, environment values, the working directory, `sandbox-exec`'s `-D` parameters and `-f` profile) are in that form, and the launcher takes them in it: step 3 above for what reaches the child, `SandboxProfile.windowsLocation` for the profile.

`ProcessInfo.environment["PATH"]` is presented to the app in POSIX form: entries separated by `:`, each written `/c/Users/…`. LAD splits `PATH` on `:` to find the agents, and a Windows path contains one. The variable is also presented under the name `PATH`; Windows spells it `Path`, and a Swift dictionary tells the two apart. `HOME` and `TMPDIR`, which Windows does not set but a shell or a parent may, are presented in the Mac form when they are set.

The pins and `Process` accept the POSIX drive form, the Mac form and Windows' forms anywhere they accept a path: the `FileManager` pins for permissions (`createDirectory`, `createFile`, `setAttributes`, `attributesOfItem`), `isExecutableFile(atPath:)`, and `fileExists(atPath:)`, which is pinned for this. A path is in the POSIX drive form when its first component is one letter. `URL` needs nothing: it keeps such a path as it is, and reads the Mac form as the drive path it names.

`fileExists(atPath:)` also applies the `.exe` rule of step 2. Mac code that looks for a tool asks whether `…/bin/claude` exists before it asks whether it is executable, and on Windows the file is `claude.exe`. The cost is that a path with no extension "exists" when only its `.exe` does.

An app that joins a `PATH` of its own puts paths taken from URLs between the colons: `/C:/Users/me/bin` (or, written by hand, `C:/Users/me/bin`). Step 4 puts such an entry, which the split cuts in two (`/C` and `/Users/me/bin`, or `C` and `/Users/me/bin`), together again.

## The sandbox

### From a profile to a policy

`sandbox-exec` takes a profile written in a small Lisp. A general interpreter for that language is out of scope. The shim reads the subset that says what LAD's profile says, and rejects anything else (`Sources/FoundationCompat/SandboxProfile.swift`):

- `(version 1)` and `(deny default)` are required. A profile that allows by default is refused.
- `(allow file-read* …)` and `(allow file-write* …)` with `subpath` and `literal` filters, whose arguments are strings or `(param "NAME")` with the value given by `-D NAME=VALUE`. A rule with no filter, which would allow every file, is refused.
- `(allow process-exec (literal …))`: the programs that may be started. The command given to `sandbox-exec` must be one of them, or the launch fails.
- `(allow network* …)` in any form: network access is requested.
- Rules that allow operations with no Windows counterpart (`mach-lookup`, `sysctl-read`, `signal`, `file-map-executable`, `file-read-metadata`) are accepted and ignored. Allowing something that does not exist grants nothing.
- A file rule about a Mac location, that is a path that starts at a Mac's root and names no drive (`/System`, `/usr/lib`, `/Library/Fonts`, `/dev/null`, `/` itself), is dropped. What a sandboxed process needs of Windows itself it can read already.
- Any other operation, filter or form is an error that names it, and so is any `deny` rule other than `(deny default)`: a rule that narrows cannot be skipped. The launch fails; it does not proceed with a weaker sandbox.

Of `sandbox-exec`'s own options, `-f`, `-p` and `-D` are read. `-n`, a profile by name, is refused: the named profiles are Apple's.

The result is a policy: places the child may read, places it may write, the programs it may be, and whether it may use the network. It may never start other processes: the subset has no rule that would allow it.

A script is not started in a sandbox. It would be two programs, the interpreter and the script, and only what the profile names may start; the app names the interpreter as the command, as LAD does.

**A virtual environment's `python.exe`.** On Windows this file is not Python. It is CPython's redirector, which starts the real interpreter as a second process and waits for it; a sandbox that allows one process cannot run it. So a sandboxed launch, and only a sandboxed one, starts the real interpreter in its place and sets `__PYVENV_LAUNCHER__` to the environment's `python.exe`, as the redirector would. The path is written with backslashes: given `C:/…`, Python starts outside the environment.

- A program is taken for a redirector when it is called `python.exe` or `pythonw.exe`, the folder above its own holds a `pyvenv.cfg`, that file has a `home = <folder>` line naming an absolute folder, and `<home>` holds a file of the same name that is not the program itself.
- The interpreter must be a file the profile's read rules cover. If it is not, the launch fails with a message naming it. It is checked where it really is: its path as the system resolves it when it opens it (`.` and `..` gone, every link and junction followed), against the profile's locations resolved the same way, and that resolved path is the program started. A `home` that only reads as if it were inside a readable location (`<runtime>\..\elsewhere`, or a junction inside the runtime) is refused.
- The profile's `process-exec` rule is checked against the command the app gave, which is the environment's `python.exe`. The interpreter itself need not be named there. LAD's profile cannot name it: on Windows LAD passes the environment's `python.exe` as both `PYTHON` and `ENTRY_PYTHON`, because there is no symbolic link to resolve. What decides which file runs is the environment's own configuration, inside a location the app exposed, and whatever runs is confined like any sandboxed child.

### Enforcing it

The child runs in a less-privileged AppContainer that holds the `registryRead` capability, born inside a job object (`Sources/FoundationCompat/Sandbox.swift`). This needs Windows 10 version 1607 or later; on anything older the launch fails.

| Requirement | Mechanism |
| --- | --- |
| Read and write only the listed directories | The AppContainer's identity has no access to the user's files. The launcher grants read access to the read locations and modify access to the write locations, by adding entries to their access control lists. |
| Not let in by what a machine grants every packaged app | The AppContainer is a less-privileged one (the all-application-packages policy is opted out of at creation). Entries naming ALL APPLICATION PACKAGES, which may cover folders of the user's, do not apply to it; only entries naming its own identity, the launch's capabilities, or ALL RESTRICTED APPLICATION PACKAGES do. |
| Python, and what it loads, can run | The `registryRead` capability: without it a less-privileged AppContainer cannot load a library that carries a manifest (see "Measured" below). |
| Nothing it writes outside the output folder outlives it | It has no folder or registry key of its own: the folders and the registry storage Windows makes for an AppContainer profile are deleted before every launch. |
| No network | The child's token has no network capability. A profile that allows the network gets the three network capabilities. A connection to a listener on the loopback address outside the sandbox is refused (measured; see "Measured" below for the less-privileged AppContainer without `registryRead`, which was not refused). |
| No child processes | The child-process policy attribute at creation, and a job object limited to one process. |
| Dies with the app | The job object is set to kill its processes when the last handle to it closes. The app holds the only handle. The process is created inside the job (`PROC_THREAD_ATTRIBUTE_JOB_LIST`, Windows 10 and later), so there is no moment at which it exists outside it. It is created suspended; that it is in the job is checked before it is let run, and a process that is not is ended without having run. |
| No access to the desktop, clipboard or other windows | The job object's user-interface restrictions, all of them. |

Details that matter:

- **One identity per app.** The AppContainer is named after the app's bundle identifier (`WSU.<identifier>`; the executable's name where there is no bundle identifier), so its grants do not accumulate under a new name on every launch.
- **A profile, without its folders.** Windows will not create a process in an AppContainer it has no profile registered for: the attempt fails with "file not found". So the profile is registered. A profile comes with folders under `%LOCALAPPDATA%\Packages\<name>`, writable to the child and outliving it. The launcher deletes them before every launch and fails the launch if they cannot be deleted. Windows does not make them again when a process starts, and the child cannot, having no right to write where they were. The deletion never follows a link or junction it finds in those folders, but removes the link itself: it runs with the user's rights, and what is there may have been put there by a sandboxed process, in a version of this code that let it write there.
- **A profile, without its registry storage.** A profile also has a key of its own, `HKEY_CURRENT_USER\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppContainer\Storage\<name>`, which the child can write once it holds `registryRead`. It is deleted before every launch, the whole key, after the folders, and the launch fails if it cannot be. Windows does not need it to start a process, and the child cannot make it again: it may not create keys where it was. The deletion opens every key as itself (`REG_OPTION_OPEN_LINK`) and deletes the very key it opened (`NtDeleteKey`), so a registry link is deleted and what it points at is never entered; `RegDeleteKey` and `RegDeleteTree` open keys again by name, following links, and are not used. Seen in testing: over a storage key that the test made, with a link in it, Windows refused to register the profile again ("access denied") and left lists below it that the user's deletion could not get past; that launch failed and nothing started.
- **Two kinds of grant.**
  - A location the child may only read is the runtime. It is granted to the app's identity, once: the launcher adds the entry only if the location does not already allow reading to that identity or to ALL RESTRICTED APPLICATION PACKAGES, and never removes it. Granting and removing on every launch would rewrite the list of every file of a Python runtime twice per launch.
  - A location the child may write is granted for one launch and the grant is removed when the process exits, before anyone waiting on the process is told. It is not granted to the app's identity but to a capability made for that launch: a random identifier that only that child's token holds. Items below the location that have a protected list of their own, such as the private files the app made there, get the entry themselves, and lose it again at the end.
- **When the app is killed first.** Nothing of the app's runs then, so nothing removes the launch's entries at that moment. The job object kills the child. What is left is harmless and then removed: the entries name a capability that no process will hold again, so they allow nobody anything; and every launch writes a note of where it granted (`%LOCALAPPDATA%\WSU\sandbox-grants`) before it grants, which the app's next sandboxed launch reads, removing the dead launch's entries and then the note. A launch is known to be dead when the named event it holds is gone. The entries have to go even though they allow nothing, because they show in the folder's mode, and LAD cleans up only build folders whose mode is exactly `0700`.
- **Granting needs the right to change the list.** If a location's list cannot be changed, the launch fails with a message saying which and why, and what had been granted is taken back. It does not fall back. A read location is granted only when its own list does not already let in the AppContainer's identity or ALL RESTRICTED APPLICATION PACKAGES, the one group a less-privileged AppContainer belongs to. A Python the user installed under Program Files needs no grant: Windows gives that group read access to Program Files and to the system directory.
- **The launcher adds nothing.** Only locations the profile names are granted. The program itself is not granted separately: it must be inside a location the profile lets the child read.
- **Inherited handles still work.** The child's standard input, output and error are handles the parent opened, which an AppContainer process may use.
- **The FIFO.** A named pipe is reachable from an AppContainer only if its access control list says so. When a sandboxed launch has a FIFO among its arguments, the launcher adds the launch's capability to that pipe, for reading, before starting the child. It does so through the descriptor layer (`_wsuWithPipe(forFIFO:)`), on the pipe's own handle: opening the pipe by name to change its list would take the one place a reader has.
- **Temporary files, and the environment.** Windows will not create a process in an AppContainer unless its environment has `LOCALAPPDATA`, so the launcher adds the app's own value when an explicit environment lacks it. Windows then replaces it in the child: `LOCALAPPDATA` becomes the AppContainer's folder (`%LOCALAPPDATA%\Packages\<name>\AC`), and `TEMP` and `TMP` its `Temp` folder, whatever the launcher passed. The mapping of step 4 therefore does not reach a sandboxed child, and since the launcher has deleted those folders, the child's `TEMP` and `TMP` name a folder that does not exist and that it cannot make. Code that asks Windows for the temporary folder gets a path it cannot use. A worker that honours `TMPDIR` is unaffected: LAD points `TMPDIR` inside the output folder, and Python looks at `TMPDIR` first, so Python's temporary files land in the output folder; this is tested with the system's Python.
- **A private folder the child makes.** A folder the child makes in a location it may write inherits that location's list, the launch's capability included, and the child can use it. Not if it is made with a protected list of its own: since Python 3.13, `os.mkdir(path, 0o700)` (and so `tempfile.mkdtemp` and `TemporaryDirectory`) gives the folder a protected list for the owner, SYSTEM and Administrators, which lets no AppContainer in, and the child is shut out of the folder it just made (measured with LAD's worker: "Access is denied" on its `.step-validation-*` folder). The launcher cannot change what the child asks for. LAD's runtime does it, in its sandboxed processes only: there a folder asked for with mode `0o700` inherits its parent's list (`Apps/LAD/Runtime/shims/sitecustomize.py`, item 6). The parent is the private output folder, so the folder is as private as a Mac's `0o700` there. Another app's Python child in this sandbox meets the same, and needs the same in its own runtime.
- **No console.** The child is created detached. A console would be a second process in a job that allows one.

### Measured: the less-privileged AppContainer and `registryRead`

Measured on Windows 11 (build 26300) in work package 2.5B, with the launch probe and with Python, before the capability was adopted. The lead's ruling: a less-privileged AppContainer with `registryRead`, its registry storage treated as its folders are.

- **Without `registryRead`, Python cannot start.** A library that carries an embedded manifest, as CPython's `python3xx.dll` and most extension modules (`.pyd`) do, fails to load with "access denied", and Python dies at start with `STATUS_ACCESS_DENIED` (`0xC0000022`). The files themselves were readable to it, and libraries without a manifest from the same folder loaded. The loader makes an activation context for such a library, and that reads the machine's registry, which a less-privileged AppContainer cannot open without the capability (`HKLM\SOFTWARE\...`, `HKLM\SYSTEM\...`: access denied). No grant on a file can stand in for it. Measured with the system's Python 3.12 and with LAD's runtime (Python 3.14, package 2.7).
- **Without `registryRead`, it was not kept off the loopback address.** A less-privileged AppContainer holding only the launch's capability connected to a listener on `127.0.0.1` outside the sandbox, on every try, including 30 seconds after its profile was registered. A plain AppContainer did not (the connection timed out), and a less-privileged one that also holds `registryRead` does not (refused at once, `WSAEACCES`); a second capability of the launcher's own made no difference. Why `registryRead` changes this is not explained. Whether any of them reaches the outside network was not measured: the tests stay on the loopback address.
- **With `registryRead`,** before its storage was removed, the child could create a key under its AppContainer's registry storage, which outlived the child. Hence the removal before every launch.

### What it does not match

### What it does not match

- macOS denies by default per operation; an AppContainer denies by identity. Whatever grants access to ALL RESTRICTED APPLICATION PACKAGES is reachable, and writable if it says so. Windows gives that group read access to the system directory and Program Files, which is what lets any program run at all; so the child can read the system's files and see what is installed under Program Files, which the Mac profile does not allow beyond the system locations it lists. Windows opens a few of the user's own folders to that group too: the user's own fonts (`%LOCALAPPDATA%\Microsoft\Windows\Fonts`), which LAD's runtime lists while importing CadQuery, is readable to the child. Entries for ALL APPLICATION PACKAGES, which is what applications and some machines' own folders grant (the temporary folder of the machine this was built on grants it everything), do not apply.
- **The child can read most of the machine's registry.** `registryRead` lets it read every key that grants that capability, which is most of `HKEY_LOCAL_MACHINE` (not the SAM or SECURITY hives), as a plain AppContainer can through ALL APPLICATION PACKAGES: the machine's configuration and what is installed on it. The Mac profile allows nothing of the kind beyond `sysctl-read`. It cannot write there, and the one key of the user's it could write, its profile's storage, is gone before it starts.
- There is no equivalent of `file-read-metadata` everywhere: the child cannot stat arbitrary paths. LAD's worker does not rely on it.
- A rule covers what exists when the launch starts and what the child creates. A file the app creates with a private mode inside the output folder while the child runs is not reachable by the child.
- A read grant on the runtime stays, for the app's identity. Any later sandboxed launch of the same app can read every location that any earlier profile of that app let it read.
- The child's `TEMP` and `TMP` name a folder that does not exist (above). A program that does not honour `TMPDIR` and needs a temporary file fails where on a Mac it would have been denied.
- A sandboxed child can open sockets, listen on the loopback address and connect to itself. A connection to another process's listener on the loopback address is refused (tested). That it cannot reach the outside network rests on its having no network capability; it is not tested, because the tests stay on the loopback address. On a Mac the profile denies it sockets altogether.
- The loopback address is closed between an AppContainer and other processes whatever its network capabilities. A profile that allows the network gets the outside network, not connections to services on the same machine. A less-privileged AppContainer without `registryRead` was found not to be kept off it (see "Measured"); what closes it is therefore not understood, only tested.
- Nothing bounds the size of the files the child writes. LAD's worker bounds them with `setrlimit(RLIMIT_FSIZE)`, which Windows does not have, and a job object has no limit on file size or disk use. A watch on the output folder could end the job after a file has passed a ceiling; it could not stop the file from being written, since a file's size can be set in one call. It is not built. The worker can fill the volume the output folder is on. What bounds the damage: the output folder is the only place the child can write, so nothing else of the user's is overwritten; the job dies with the app, and with `terminate()`, so the writing stops when the app stops it or goes; and the folder is the app's to clean, which LAD does when the build's results are dropped and, for folders a crash left behind, the first time it makes a build folder after it starts again (`EngineBuildArtifacts`: every folder there whose lease no live worker holds and whose mode is exactly `0700`, which is why the launcher's grants must not outlive a launch). Until then a full volume affects everything else on it. The runtime's `resource` module (package 2.7) keeps the worker's own limit and ends the worker when a file it can see has passed it; that bounds a careless program, not one that means to fill the disk.
- If a less-privileged AppContainer cannot be made (it needs Windows 10 version 1607 or later, and AppContainers are disabled in some locked-down configurations), sandboxed launches fail. There is no weaker mode. An adapter may not opt out of this for a profile that denies by default.

## Finding the agents

LAD's searches for Codex and Claude Code, and what a Windows installation looks like to them:

| Agent | Where LAD looks | On Windows |
| --- | --- | --- |
| Claude Code | `~/.local/bin/claude` | Found: the native installer puts `claude.exe` there. |
| | `~/.vscode/extensions/anthropic.claude-code-*/resources/native-binary/claude` (also Insiders and Cursor) | Found: the extension has `claude.exe` there. |
| | `claude` in each directory of `PATH`, then `~/.npm-global/bin` and the nvm folders | Found when a `claude.exe` is there. An npm installation is not: it puts a `claude.cmd` and a shell script in `%APPDATA%\npm`, neither of which is run. |
| | `/opt/homebrew/bin`, `/usr/local/bin`, `~/.claude/local` | Mac locations; nothing there. |
| Codex | `codex` in each directory of `PATH`, then `~/.local/bin`, `~/.npm-global/bin`, the nvm folders | Found when a `codex.exe` is there. An npm installation is not, as for Claude Code. |
| | `/Applications/Codex.app`, `ChatGPT.app` | Mac bundles; nothing there. The Windows desktop app is a Store package and is not searched. |
| | `~/.vscode/extensions/openai.chatgpt-*/bin/macos-aarch64/codex` | The Windows extension has `bin\windows-x86_64\codex.exe`. Found through the adapter's pin, below. |

The one search that could never find a real Windows installation is the last. The adapter (`Apps/LAD/Overlay/AgentSearch.swift`) fixes it. LAD's own function cannot be pinned, since a module cannot hold two functions of one name; what is pinned is the Foundation call the search makes with that path, for that path only.

A path the user sets in LAD's settings is used as given. Written with forward slashes and its `.exe`, or as the path of a script with a `#!` line whose interpreter is installed, it works.

## Tests

- Each pipeline step in isolation (`LaunchPipelineTests`), and through a real launch (`ProcessTests`), with a small helper executable, `wsu-launch-probe`, that reports its arguments, environment, open handles and what it can reach. Paths in a Mac app's form, in arguments, the environment, the working directory and a joined `PATH`, whole and embedded (Claude Code's `--mcp-config`, a prompt, `=` and quoted forms, JSON's escaped slashes, a URL left alone), step by step and through a real child (`PathFormTests`), and through a sandboxed one, with the `-D` parameters and the profile's file in that form too (`SandboxTests.testPathsInAMacAppsFormReachTheSandboxAndTheChild`). The helper is written in C, because a process in an AppContainer cannot load the Swift runtime from the user's folders.
- The sandbox, with that helper (`SandboxTests`): reading inside and outside the read directories; writing inside and outside the write directory; opening a TCP connection to a listener the test starts on the loopback address; starting a child process; reading the user's profile. Each must fail or succeed as the policy says, and the test asserts on what the helper reports, not on the launcher's own belief. Each denial has a control: the same operation without the sandbox succeeds.
- Profile parsing (`SandboxProfileTests`): LAD's `script.sb` produces the expected policy; a profile with `(allow default)`, an unknown operation, or a malformed form is refused with a message naming the problem.
- Grants: after a sandboxed launch exits, the output directory's access control list is as it was; what a killed launch left is removed by the next.
- Nothing persists: a first launch tries to leave a file or key everywhere it might (its `LOCALAPPDATA`, `TEMP`, `TMP`, the profile's folders, its registry storage, a key of the user's) and a second finds none of it. The profile's folders and its registry storage are removed without following a junction or a registry link that the test puts in them, pointing at a folder or key of the test's own. The test makes the registry link with the user's own rights; none are needed beyond them.
- Handles and locks: only the handles on the list reach a child; a locked lease given as standard input keeps its lock while the child lives.
- End to end: a Python worker of LAD's shape, launched under LAD's own profile with the system's Python, reads its options from the FIFO and writes its output, and cannot reach the network, a child process or the user's files.
- LAD's own worker (`LADWorkerSandboxTests`), on LAD's runtime as LAD's installer leaves it and under LAD's own `script.sb`: CadQuery is imported, with every file it opens recorded, and a part is built through the FIFO as LAD's prepared worker does. It needs the installed runtime and LAD's checkout, named by `WSU_LAD_RUNTIME` and `WSU_LAD_UPSTREAM`, and skips without them.
- Python in the sandbox needs a Python whose folder a less-privileged AppContainer can already read (Program Files); elsewhere the tests skip rather than grant on a folder of the user's.

These tests do not need administrator rights. Creating an AppContainer profile and changing the lists of directories the user owns do not. They change access control lists only inside folders they create, and use an AppContainer profile of their own, which they delete.
