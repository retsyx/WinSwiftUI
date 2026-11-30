"""What the payload's shims promise, checked on a built and installed runtime.

    <runtime>\\python\\bin\\python3.exe -I -B -m unittest discover -s Apps\\LAD\\Runtime\\tests -v

LAD's own engine tests cover the agent server's use of the shims; these cover
what those do not: that the rest of the runtime does not see the macOS names,
what happens to links, and the file size limit.
"""
import _winapi
import errno
import importlib.util
import os
from pathlib import Path
import select
import selectors
import stat
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest

# The macOS names exist only for code in a file called agent_server.py, so the
# tests reach them through one.
AGENT_SERVER = textwrap.dedent("""
    import os, select
    def names():
        return {"O_DIRECTORY": os.O_DIRECTORY, "O_NOFOLLOW": os.O_NOFOLLOW, "O_CLOEXEC": os.O_CLOEXEC,
                "O_NONBLOCK": os.O_NONBLOCK, "kqueue": select.kqueue, "kevent": select.kevent,
                "VNODE": select.KQ_FILTER_VNODE, "PROC": select.KQ_FILTER_PROC, "ADD": select.KQ_EV_ADD,
                "CLEAR": select.KQ_EV_CLEAR, "ONESHOT": select.KQ_EV_ONESHOT, "WRITE": select.KQ_NOTE_WRITE,
                "EXIT": select.KQ_NOTE_EXIT}
""")


def clean_environment(**extra):
    # The least a child of LAD has. CadQuery cannot be imported without a home directory.
    return {"SystemRoot": os.environ["SystemRoot"], "USERPROFILE": tempfile.gettempdir(), **extra}


class ShimTests(unittest.TestCase):
    def setUp(self):
        holder = tempfile.TemporaryDirectory()
        self.addCleanup(holder.cleanup)
        self.folder = Path(holder.name).resolve()
        (self.folder / "agent_server.py").write_text(AGENT_SERVER)
        spec = importlib.util.spec_from_file_location("lad_shim_probe", self.folder / "agent_server.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.posix = module.names()
        self.directory_flags = os.O_RDONLY | self.posix["O_DIRECTORY"] | self.posix["O_NOFOLLOW"] | self.posix["O_CLOEXEC"]

    def directory(self, path):
        descriptor = os.open(path, self.directory_flags)
        self.addCleanup(os.close, descriptor)
        return descriptor

    def test_venv_puts_executables_in_bin_with_lads_own_command(self):
        subprocess.run([sys._base_executable, "-I", "-B", "-m", "venv", "--copies", "--system-site-packages",
                        "--without-pip", str(self.folder / "venv")], check=True, env=clean_environment())
        self.assertTrue((self.folder / "venv/bin/python.exe").is_file())
        self.assertFalse((self.folder / "venv/Scripts").exists())
        inside = subprocess.run([str(self.folder / "venv/bin/python.exe"), "-I", "-c",
                                 "import sys, sysconfig, cadquery; print(sys.prefix); print(sysconfig.get_path('scripts'))"],
                                check=True, capture_output=True, text=True, env=clean_environment())
        self.assertEqual(inside.stdout.split(), [str(self.folder / "venv"), str(self.folder / "venv/bin")])

    def test_standard_streams_are_utf8_without_being_asked(self):
        echo = subprocess.run([sys.executable, "-I", "-c", "import sys; print(sys.stdin.read() + '≤', end='')"],
                              input="Ø×".encode(), capture_output=True, env=clean_environment(), check=True)
        self.assertEqual(echo.stdout.decode("utf-8"), "Ø×≤")

    def test_the_rest_of_the_runtime_does_not_see_the_macos_names(self):
        for module, name in [(os, "O_DIRECTORY"), (os, "O_NOFOLLOW"), (os, "O_CLOEXEC"), (os, "O_NONBLOCK"),
                             (select, "kqueue"), (select, "kevent"), (select, "KQ_FILTER_VNODE")]:
            self.assertFalse(hasattr(module, name), name)
        self.assertIs(selectors.DefaultSelector, selectors.SelectSelector)
        self.assertNotIn(os.open, os.supports_dir_fd)
        # Calls that Windows Python accepts go where they always went.
        path = self.folder / "plain.txt"
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_BINARY)
        os.write(descriptor, b"plain")
        os.close(descriptor)
        os.replace(path, self.folder / "moved.txt")
        os.unlink(self.folder / "moved.txt")
        self.assertEqual(sorted(os.listdir(self.folder)), ["agent_server.py"])
        with self.assertRaises(FileNotFoundError):
            os.unlink(self.folder / "moved.txt")

    def test_directory_descriptors_open_create_rename_and_remove(self):
        root = self.directory(self.folder)
        self.assertTrue(stat.S_ISDIR(os.fstat(root).st_mode))
        os.mkdir(self.folder / "inner")
        inner = self.directory_flags and os.open("inner", self.directory_flags, dir_fd=root)
        self.addCleanup(os.close, inner)
        created = os.open("new.tmp", os.O_WRONLY | os.O_CREAT | os.O_EXCL | self.posix["O_NOFOLLOW"], 0o600, dir_fd=inner)
        with os.fdopen(created, "wb") as stream:
            stream.write(b"\r\nbytes\x1a stay as written")
        with self.assertRaises(FileExistsError):
            os.open("new.tmp", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=inner)
        os.replace("new.tmp", "new.json", src_dir_fd=inner, dst_dir_fd=inner)
        os.replace("new.json", "moved.json", src_dir_fd=inner, dst_dir_fd=root)
        self.assertEqual(os.listdir(self.folder / "inner"), [])
        opened = os.open("moved.json", os.O_RDONLY | self.posix["O_NOFOLLOW"] | self.posix["O_NONBLOCK"], dir_fd=root)
        with os.fdopen(opened, "rb") as stream:
            info = os.fstat(stream.fileno())
            self.assertTrue(stat.S_ISREG(info.st_mode) and info.st_nlink == 1)
            self.assertEqual(stream.read(), b"\r\nbytes\x1a stay as written")
        os.link(self.folder / "moved.json", self.folder / "second-name.json")
        opened = os.open("moved.json", os.O_RDONLY, dir_fd=root)
        self.assertEqual(os.fstat(opened).st_nlink, 2)
        os.close(opened)
        os.unlink("moved.json", dir_fd=root)
        with self.assertRaises(FileNotFoundError):
            os.unlink("moved.json", dir_fd=root)
        with self.assertRaises(FileNotFoundError):
            os.open("moved.json", os.O_RDONLY, dir_fd=root)
        with self.assertRaises(OSError):
            os.open("second-name.json", self.directory_flags, dir_fd=root)   # not a directory

    def test_links_are_refused_not_followed(self):
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        (Path(outside.name) / "secret.txt").write_text("outside the workspace")
        # A junction needs no privilege to make, and redirects a directory as a symbolic link does.
        _winapi.CreateJunction(outside.name, str(self.folder / "junction"))
        root = self.directory(self.folder)
        with self.assertRaises(OSError) as refused:
            os.open("junction", self.directory_flags, dir_fd=root)
        self.assertEqual(refused.exception.errno, errno.ELOOP)
        with self.assertRaises(OSError):
            os.open(self.folder / "junction", self.directory_flags)
        try:
            os.symlink(Path(outside.name) / "secret.txt", self.folder / "link.txt")
        except OSError:
            self.skipTest("This account may not create symbolic links; the junction case ran.")
        with self.assertRaises(OSError) as refused:
            os.open("link.txt", os.O_RDONLY | self.posix["O_NOFOLLOW"], dir_fd=root)
        self.assertEqual(refused.exception.errno, errno.ELOOP)
        # Removing and renaming act on the link, never on what it names.
        os.replace("link.txt", "renamed.txt", src_dir_fd=root, dst_dir_fd=root)
        os.unlink("renamed.txt", dir_fd=root)
        self.assertEqual((Path(outside.name) / "secret.txt").read_text(), "outside the workspace")

    def test_kqueue_reports_a_changed_directory_and_an_exited_process(self):
        kevent = self.posix["kevent"]
        os.mkdir(self.folder / "responses")
        watched = self.directory(self.folder / "responses")
        queue = self.posix["kqueue"]()
        self.addCleanup(queue.close)
        queue.control([kevent(watched, filter=self.posix["VNODE"], flags=self.posix["ADD"] | self.posix["CLEAR"],
                              fflags=self.posix["WRITE"])], 0, 0)
        started = time.monotonic()
        self.assertEqual(queue.control(None, 3, 0.3), [])
        self.assertGreaterEqual(time.monotonic() - started, 0.25)
        (self.folder / "responses/answer.tmp").write_text("{}")
        self.assertEqual([(event.ident, event.filter) for event in queue.control(None, 3, 5)], [(watched, self.posix["VNODE"])])
        (self.folder / "responses/answer.tmp").replace(self.folder / "responses/answer.json")
        self.assertEqual(len(queue.control(None, 3, 5)), 1)
        self.assertEqual(queue.control(None, 3, 0.05), [])

        child = subprocess.Popen([sys.executable, "-I", "-c", "input()"], stdin=subprocess.PIPE, env=clean_environment())
        queue.control([kevent(child.pid, filter=self.posix["PROC"], flags=self.posix["ADD"] | self.posix["ONESHOT"],
                              fflags=self.posix["EXIT"])], 0, 0)
        self.assertEqual(queue.control(None, 3, 0.2), [])
        child.communicate(b"\n")
        self.assertEqual([event.filter for event in queue.control(None, 3, 10)], [self.posix["PROC"]])
        with self.assertRaises(ProcessLookupError):
            queue.control([kevent(child.pid, filter=self.posix["PROC"], flags=self.posix["ADD"], fflags=self.posix["EXIT"])], 0, 0)
        with self.assertRaises(NotImplementedError):
            queue.control([kevent(watched, filter=-1, flags=self.posix["ADD"])], 0, 0)

    def test_file_size_limit_keeps_setrlimits_rules(self):
        code = textwrap.dedent("""
            import resource
            assert resource.getrlimit(resource.RLIMIT_FSIZE) == (resource.RLIM_INFINITY, resource.RLIM_INFINITY)
            resource.setrlimit(resource.RLIMIT_FSIZE, (96_000_000, 96_000_000))
            resource.setrlimit(resource.RLIMIT_FSIZE, (1_000, 2_000))
            for limits in [(3_000, 2_000), (1_000, 96_000_000), (1_000, resource.RLIM_INFINITY), (1,), "ab"]:
                try:
                    resource.setrlimit(resource.RLIMIT_FSIZE, limits)
                except ValueError:
                    continue
                raise AssertionError(limits)
            assert resource.getrlimit(resource.RLIMIT_FSIZE) == (1_000, 2_000)
            for use in [lambda: resource.getrlimit(7), lambda: resource.setrlimit(7, (1, 1))]:
                try:
                    use()
                except ValueError:
                    continue
                raise AssertionError("another resource was accepted")
            try:
                resource.RLIMIT_NOFILE
            except AttributeError as error:
                assert "RLIMIT_NOFILE" in str(error)
            else:
                raise AssertionError("a limit this runtime does not have was offered")
        """)
        subprocess.run([sys.executable, "-I", "-c", code], check=True, env=clean_environment())

    def test_a_file_past_the_limit_ends_the_process(self):
        output = self.folder / "output"
        output.mkdir()
        (output / "input.step").write_bytes(b"0" * 3_000_000)   # there before the limit: may stay
        code = textwrap.dedent("""
            import os, resource, sys, time
            resource.setrlimit(resource.RLIMIT_FSIZE, (1_000_000, 1_000_000))
            folder = os.environ["LAD_MODEL_OUTPUT"]
            with open(os.path.join(folder, "small.bin"), "wb") as stream:
                stream.write(b"0" * 1_000_000)
            time.sleep(1)
            print("at the limit", flush=True)
            with open(os.path.join(folder, sys.argv[1]), "ab") as stream:
                stream.write(b"0" * 1_000_001)
                stream.flush()
                time.sleep(30)
            print("never reached", flush=True)
        """)
        for name in ("large.bin", "input.step"):
            with self.subTest(grown=name):
                started = time.monotonic()
                ended = subprocess.run([sys.executable, "-I", "-c", code, name], capture_output=True, timeout=60,
                                       env=clean_environment(LAD_MODEL_OUTPUT=str(output)))
                self.assertEqual(ended.returncode, 153, ended.stderr)
                self.assertEqual(ended.stdout.split(), [b"at", b"the", b"limit"])
                self.assertIn(b"past the 1000000-byte limit", ended.stderr)
                self.assertLess(time.monotonic() - started, 10)
        # Standard error itself is a file LAD gives the worker; it is bounded too.
        log = self.folder / "stderr.log"
        flood = "import resource, sys\nresource.setrlimit(resource.RLIMIT_FSIZE, (1_000_000, 1_000_000))\nwhile True: print('x' * 1000, file=sys.stderr)"
        with open(log, "wb") as stream:
            ended = subprocess.run([sys.executable, "-I", "-c", flood], stderr=stream, timeout=60, env=clean_environment())
        self.assertEqual(ended.returncode, 153)
        self.assertLess(log.stat().st_size, 200_000_000)


if __name__ == "__main__":
    unittest.main()
