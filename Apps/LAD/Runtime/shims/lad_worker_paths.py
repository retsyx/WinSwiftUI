"""In LAD's worker, the string of a path is written as Foundation writes it.

The worker tells the app where it put its results:

    brep = (output / "model.brep").resolve()
    preview["brepPath"] = str(brep)

and the app compares that string, character for character, with the path it
built itself from the folder it gave the worker. On macOS both are the same
text. On Windows, Python writes C:\\Users\\me\\...\\model.brep and Foundation
writes C:/Users/me/.../model.brep, and every build would be refused. Neither
side can change: both are LAD's. This is the one place that is ours.

install() makes str(path) and os.fspath(path) of a Windows pathlib path use
forward slashes, in the process that calls it. sitecustomize calls it for
LAD's worker.py and for nothing else. Windows takes forward slashes in every
file call, and so do the libraries the worker uses (LAD's engine tests pass
this way), so the paths still open what they named.

What is exempt: a path in a device namespace, \\\\.\\pipe\\name or \\\\?\\C:\\..., keeps
its backslashes. Windows documents \\\\?\\ names as passed on unparsed; the FIFO the
app hands a prepared worker is a \\\\.\\pipe\\ name, and it stays the text the app
gave. (On Windows 11 both spellings of a pipe name opened the same pipe, so for
pipes this is a precaution.)

What it does not do: os.path functions and os.getcwd() return what they always
did. Only pathlib paths change, because those are what the worker reports.

pathlib itself keeps working on the string it has always had. Four members of
PureWindowsPath are replaced, and tests/test_shims.py runs the same battery of
path operations with and without them and requires the same answers:

  __str__, __fspath__   the two the worker's callers see
  _str_normcase         what equality, hashing and ordering compare: still the
                        backslash form, whichever slashes a string was cached
                        with. Without this, sorted() orders C:/a b before C:/a/b
                        where pathlib orders it after (measured on 3.14.10).
  full_match            matches against the string with pathlib's own separator.
                        Without this, full_match("*") matches a whole path.
"""
import pathlib
import threading


def install():
    windows = pathlib.PureWindowsPath
    if getattr(windows, "_lad_foundation_form", False):
        return
    native = pathlib.PurePath.__str__
    full_match = pathlib.PurePath.full_match
    inside = threading.local()

    def __str__(self):
        text = native(self)
        if getattr(inside, "pathlib", False):
            return text.replace("/", "\\")
        return text if text.startswith(("\\\\.\\", "\\\\?\\")) else text.replace("\\", "/")

    def _str_normcase(self):
        try:
            return self._str_normcase_cached
        except AttributeError:
            # iterdir and glob make a child's string from its parent's, so a cached string can hold either slash.
            self._str_normcase_cached = native(self).replace("/", "\\").lower()
            return self._str_normcase_cached

    def _full_match(self, pattern, *, case_sensitive=None):
        inside.pathlib = True
        try:
            return full_match(self, pattern, case_sensitive=case_sensitive)
        finally:
            inside.pathlib = False

    _full_match.__name__ = _full_match.__qualname__ = "full_match"
    windows.__str__ = windows.__fspath__ = __str__
    windows._str_normcase = property(_str_normcase)
    windows.full_match = _full_match
    windows._lad_foundation_form = True
