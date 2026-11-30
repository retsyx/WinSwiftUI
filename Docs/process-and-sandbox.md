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

`FoundationCompat` declares `Process`, with Foundation's API. The toolchain probe showed that a type declared in a module that re-exports Foundation takes precedence over Foundation's for code that imports it, and every app file imports `FoundationCompat`. The shim's `Process` wraps Foundation's and adds a launch pipeline. Nothing about an app's source changes.

This belongs to the general layer. Any macOS app that launches processes meets the same differences.

### The launch pipeline

When `run()` is called, in this order:

1. **Virtual executables.** If the executable is one of a small table of macOS system paths, it is replaced.
   - `/usr/bin/tar` becomes the system's `tar.exe`, which accepts the same options LAD uses.
   - `/usr/bin/sandbox-exec` is not replaced by a program: it switches the launch into sandbox mode (next section) and the real command is taken from its arguments.
   - `/usr/bin/env`, `/bin/sh` and the rest are not provided. A launch of an unknown system path fails with `ENOENT`, as on a Mac without that tool.
2. **Executable resolution.** A path with no extension that does not exist, where the same path with `.exe` does, means the latter. This is what makes `venv/bin/python` work.
3. **FIFO arguments.** An argument that is the path of a FIFO made with `mkfifo` is replaced by the pipe's Windows name, since the child cannot open a FIFO by its path (`Docs/darwin-descriptors.md`, last section).
4. **Environment.** If the app set an explicit environment, the child gets it, plus what a Windows process cannot run without: `SystemRoot`, and `TEMP` and `TMP` taken from `TMPDIR` when that is set, and `USERPROFILE` from `HOME`. A `PATH` made only of macOS system directories becomes the Windows system directory.
5. **Launch,** sandboxed or not.

The same table and the same resolution rule answer `FileManager.isExecutableFile(atPath:)`, which is pinned in the standard overlay, so that LAD's checks before launching agree with what launching will do.

`ProcessInfo.environment["PATH"]` is presented to the app in POSIX form: entries separated by `:`, each written `/c/Users/…`. The pins and `Process` accept that form anywhere they accept a path. LAD splits `PATH` on `:` to find the agents, and a Windows path contains one.

## The sandbox

### From a profile to a policy

`sandbox-exec` takes a profile written in a small Lisp. A general interpreter for that language is out of scope. The shim reads the subset that says what LAD's profile says, and rejects anything else:

- `(version 1)` and `(deny default)` are required. A profile that allows by default is refused.
- `(allow file-read* …)` and `(allow file-write* …)` with `subpath` and `literal` filters, whose arguments are strings or `(param "NAME")` with the value given by `-D NAME=VALUE`.
- `(allow process-exec (literal …))`: the programs that may be started. In practice, the interpreter itself.
- `(allow network* …)` in any form: network access is requested.
- Rules that allow operations with no Windows counterpart (`mach-lookup`, `sysctl-read`, `signal`, `file-map-executable`, `file-read-metadata`) are accepted and ignored. Allowing something that does not exist grants nothing.
- Apple system locations in the file rules (`/System`, `/usr/lib`, `/Library/Fonts`, `/dev/null`) are dropped. Their Windows counterparts are readable by a sandboxed process already.
- Any other operation, filter or form is an error that names it. The launch fails; it does not proceed with a weaker sandbox.

The result is a policy: directories the child may read, directories it may write, whether it may use the network, and whether it may start other processes.

### Enforcing it

The child runs in an AppContainer with a job object:

| Requirement | Mechanism |
| --- | --- |
| Read and write only the listed directories | The AppContainer's identity has no access to the user's files. The launcher grants that identity read access to the read directories and modify access to the write directories, by adding entries to their access control lists. |
| No network | The AppContainer is created with no network capabilities. |
| No child processes | The child-process policy attribute at creation, and a job object limited to one process. |
| Dies with the app | The job object is set to kill its processes when the last handle to it closes. |
| No access to the desktop, clipboard or other windows | The job object's user-interface restrictions. |

Details that matter:

- **One identity per app.** The AppContainer profile is named after the app's bundle identifier, so its grants do not accumulate under a new name on every launch.
- **Grants are scoped and removed.** The runtime directories are granted once, when first used. An output directory is granted for one launch and the grant is removed when the process exits. The app deletes that folder soon after in any case.
- **Granting needs the right to change the list.** If a directory's list cannot be changed, as with a Python the user installed under Program Files, the launch fails with a message saying which directory and why. It does not fall back.
- **Inherited handles still work.** The child's standard input, output and error are handles the parent opened, which an AppContainer process may use.
- **The FIFO.** A named pipe is reachable from an AppContainer only if its access control list says so. When a sandboxed launch has a FIFO among its arguments, the launcher adds the sandbox's identity to that pipe before starting the child.
- **Temporary files.** LAD points `TMPDIR` inside the output folder, and the pipeline maps `TEMP` and `TMP` to it, so Python's temporary files land where the child may write.

### What it does not match

- macOS denies by default per operation; an AppContainer denies by identity. A file that grants access to all application packages, as most of the Windows system directory does, is readable. For a worker that needs the system's libraries this is the same in effect.
- There is no equivalent of `file-read-metadata` everywhere: the child cannot stat arbitrary paths. LAD's worker does not rely on it.
- If AppContainer creation is unavailable (it needs Windows 8 or later and is disabled in some locked-down configurations), sandboxed launches fail. There is no weaker mode. An adapter may not opt out of this for a profile that denies by default.

## Tests

- Each pipeline step in isolation, with a small helper executable built by the test target that reports its arguments, environment and what it can reach.
- The sandbox, with that helper: reading inside and outside the read directories; writing inside and outside the write directory; opening a TCP connection to a listener the test starts on the loopback address; starting a child process; reading the user's profile. Each must fail or succeed as the policy says, and the test asserts on what the helper reports, not on the launcher's own belief.
- Profile parsing: LAD's `script.sb` produces the expected policy; a profile with `(allow default)`, an unknown operation, or a malformed form is refused with a message naming the problem.
- Grants: after a sandboxed launch exits, the output directory's access control list is as it was.
- End to end: LAD's worker launched under LAD's own profile starts, reads its options from the FIFO, and writes its output. This one waits for the Python runtime (work package 2.7).

These tests do not need administrator rights. Creating an AppContainer profile and changing the lists of directories the user owns do not.
