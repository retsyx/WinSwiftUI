"""In LAD's worker, a path is written as the app writes it, and read in that form too.

The worker tells the app where it put its results:

    brep = (output / "model.brep").resolve()
    preview["brepPath"] = str(brep)

and the app compares that string, character for character, with the path it
built itself from the folder it gave the worker. On macOS both are the same
text. On Windows the app writes a path as a Mac app does, /C:/Users/me/...
(WinSwiftUI's Docs/path-form.md), Python writes C:\\Users\\me\\..., and every
build would be refused. Neither side can change: both are LAD's. This is the
one place that is ours. Three things are done here, in the process that
calls install(); sitecustomize calls it for LAD's worker.py and for nothing
else.

1. str(path) and os.fspath(path) of a Windows pathlib path use forward
   slashes: C:/Users/me/model.brep. Windows takes forward slashes in every
   file call, and so do the libraries the worker uses (LAD's engine tests
   pass this way), so the paths still open what they named. A path keeps its
   drive letter at the front here: Python, and the native libraries the
   worker hands paths to as text, cannot open /C:/... (Win32 reads it as a
   folder called C: at the root of the current drive).

2. The worker's own JSON is written in the app's form: a string value that is
   an absolute drive path, C:/... or C:\\..., is written /C:/..., with
   forward slashes, and a UNC path //server/share/.... That is result.json,
   error.json and the replies of --serve. Only json.dumps and json.dump called
   from the worker's own file do this; the libraries it loads are untouched.

3. pathlib reads a path in the app's form as the drive path it names:
   Path("/C:/Users/me") is Path("C:/Users/me"), and Path("/C:") is the
   drive's root. The app hands the worker such paths inside JSON (--serve
   reads {"request": "/C:/...", "output": "/C:/..."} from its standard
   input). Read the usual way, /C:/... would be a folder called C: at the
   root of the current drive, which cannot exist: : is not allowed in a name.
   install_reading() does this alone, for LAD's agent server, which reads the
   paths of the images the app renders for an agent from the app's JSON.

What is exempt: a path in a device namespace, \\\\.\\pipe\\name or \\\\?\\C:\\..., keeps
its backslashes, and is never written in the app's form. Windows documents
\\\\?\\ names as passed on unparsed; the FIFO the app hands a prepared worker is
a \\\\.\\pipe\\ name, and it stays the text the app gave. (On Windows 11 both
spellings of a pipe name opened the same pipe, so for pipes this is a
precaution.)

What it does not do: os.path functions and os.getcwd() return what they always
did, and take what they always took. Only pathlib paths change, because those
are what the worker reports and what it makes of the app's paths.

pathlib itself keeps working on the string it has always had. Four members of
PureWindowsPath are replaced for 1., and tests/test_shims.py runs the same
battery of path operations with and without them and requires the same
answers:

  __str__, __fspath__   the two the worker's callers see
  _str_normcase         what equality, hashing and ordering compare: still the
                        backslash form, whichever slashes a string was cached
                        with. Without this, sorted() orders C:/a b before C:/a/b
                        where pathlib orders it after (measured on 3.14.10).
  full_match            matches against the string with pathlib's own separator.
                        Without this, full_match("*") matches a whole path.

For 3., PureWindowsPath.__init__ is given one (PurePath's, which it inherits
today, after the argument is read); WindowsPath inherits it, since Path has
none of its own on 3.14.
"""
import os
import pathlib
import sys
import threading


def read_mac_form(text):
    """A path in a Mac app's form, /C:/... or /C:\\... or /C:, as the drive path it names; any other text as it is."""
    if (len(text) >= 3 and text[0] == "/" and text[1].isascii() and text[1].isalpha() and text[2] == ":"
            and (len(text) == 3 or text[3] in "/\\")):
        return text[1:] + ("/" if len(text) == 3 else "")
    return text


def mac_form(text):
    """An absolute drive or UNC path in a Mac app's form, /C:/...; any other text as it is."""
    if len(text) >= 3 and text[0].isascii() and text[0].isalpha() and text[1] == ":" and text[2] in "/\\":
        return "/" + text.replace("\\", "/")
    if text.startswith("\\\\") and not text.startswith(("\\\\?\\", "\\\\.\\")):
        return text.replace("\\", "/")
    return text


def install_reading():
    """pathlib reads a path in a Mac app's form as the drive path it names (3. above)."""
    windows = pathlib.PureWindowsPath
    if getattr(windows, "_lad_reads_mac_form", False):
        return
    initialize = pathlib.PurePath.__init__

    def __init__(self, *args):
        initialize(self, *(read_mac_form(arg) if isinstance(arg, str) else arg for arg in args))

    windows.__init__ = __init__
    windows._lad_reads_mac_form = True


def install(worker=None):
    """In LAD's worker: 1., 3., and, given the worker's own file, 2."""
    install_reading()
    _install_forward_slashes()
    if worker is not None:
        _install_json(worker)


def _install_forward_slashes():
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


def _in_mac_form(value):
    """A JSON value with every string value that is a drive or UNC path in a Mac app's form. Keys are left alone."""
    if isinstance(value, str):
        return mac_form(value)
    if isinstance(value, dict):
        return {key: _in_mac_form(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [_in_mac_form(item) for item in value]
    return value


def _install_json(worker):
    import json
    if getattr(json, "_lad_mac_form", False):
        return
    own = os.path.normcase(os.path.abspath(worker))
    seen = {}

    def from_worker():
        # The caller of json.dumps or json.dump: two frames up from here.
        name = sys._getframe(2).f_code.co_filename
        if name not in seen:
            seen[name] = os.path.normcase(os.path.abspath(name)) == own
        return seen[name]

    dumps, dump = json.dumps, json.dump

    def mac_dumps(obj, *args, **kwargs):
        return dumps(_in_mac_form(obj) if from_worker() else obj, *args, **kwargs)

    def mac_dump(obj, fp, *args, **kwargs):
        return dump(_in_mac_form(obj) if from_worker() else obj, fp, *args, **kwargs)

    for replacement, original in ((mac_dumps, dumps), (mac_dump, dump)):
        replacement.__name__, replacement.__qualname__ = original.__name__, original.__qualname__
        replacement.__doc__, replacement.__module__ = original.__doc__, original.__module__
    json.dumps, json.dump = mac_dumps, mac_dump
    json._lad_mac_form = True
