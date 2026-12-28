#!/usr/bin/env python3
"""Export and manage image attachments for HexinAgent.

Without arguments, the chat composer calls this when Ctrl+V (or Shift+Insert)
is pressed. Exit codes tell the QML side whether to paste text normally:

  0  image saved; stdout is the file path
  3  the clipboard holds no supported image; paste text normally
  4  wl-paste is unavailable; paste text normally
  1  an image was found but could not be saved; stderr has the reason

Other modes:
  --import PATH...   copy picked image files into the persistent store and
                     print the saved paths (one per line)
  --cleanup          read a JSON list of still-referenced paths from stdin and
                     delete saved images no longer used by chat history

Image data is written under the persistent agent state folder rather than a
cache, because chat history keeps the attachment paths and resends them on
later turns.
"""

import contextlib
import json
import os
import random
import shutil
import subprocess
import sys
import time
import urllib.parse

try:
    import fcntl
except ImportError:  # pragma: no cover - Hexin is Linux-only
    fcntl = None

IMAGE_MIMES = (
    ("image/png", "png"),
    ("image/jpeg", "jpg"),
    ("image/webp", "webp"),
    ("image/gif", "gif"),
    ("image/bmp", "bmp"),
)
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp"}
MAX_INPUT = 32 * 1024 * 1024
# Files created by an import/paste are not referenced by the QML side until
# the helper exits and its stdout reaches the composer. Keep unreferenced
# copies for a grace period so a standalone --cleanup run cannot delete one
# in that window. Override with HEXINAGENT_CLEANUP_GRACE_SECONDS.
CLEANUP_GRACE_SECONDS = 60.0
CLEANUP_GRACE_ENV = "HEXINAGENT_CLEANUP_GRACE_SECONDS"
LOCK_NAME = ".hexinagent-clipboard.lock"
IN_PROGRESS_PREFIXES = (
    ".in-progress",
    ".import-in-progress",
    ".paste-in-progress",
)


def _wl(*args, timeout=15):
    return subprocess.run(
        ["wl-paste", *args],
        capture_output=True,
        timeout=timeout,
    )


def _offered_types():
    """Return offered MIME types, or None when wl-paste is not installed."""
    try:
        proc = _wl("--list-types")
    except FileNotFoundError:
        return None
    except (OSError, subprocess.TimeoutExpired):
        return set()
    if proc.returncode != 0:
        return set()
    text = proc.stdout.decode("utf-8", "replace")
    return {line.strip() for line in text.splitlines() if line.strip()}


def _sniff(data):
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    if data.startswith(b"\xff\xd8\xff"):
        return "jpg"
    if data.startswith((b"GIF87a", b"GIF89a")):
        return "gif"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if data.startswith(b"BM"):
        return "bmp"
    return None


def _image_from_uri_list(types):
    """A file copied in a file manager arrives as text/uri-list, not image/*."""
    if "text/uri-list" not in types:
        return None
    try:
        proc = _wl("--type", "text/uri-list", "--no-newline")
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    for line in proc.stdout.decode("utf-8", "replace").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parsed = urllib.parse.urlparse(line)
        if parsed.scheme != "file" or parsed.netloc not in ("", "localhost"):
            continue
        path = urllib.parse.unquote(parsed.path)
        if not path or os.path.splitext(path)[1].lower() not in IMAGE_EXTS:
            continue
        if os.path.isfile(path):
            return path
    return None


def pick_clipboard_image():
    """Find an image on the clipboard.

    Returns ("bytes", (ext, data)), ("file", path), "missing" when wl-paste
    is unavailable, or None when the clipboard has no supported image.
    """
    types = _offered_types()
    if types is None:
        return "missing"

    chosen = None
    for mime, _ext in IMAGE_MIMES:
        if mime in types:
            chosen = mime
            break
    if chosen:
        try:
            proc = _wl("--type", chosen, "--no-newline")
        except FileNotFoundError:
            return "missing"
        except subprocess.TimeoutExpired:
            raise ValueError("wl-paste timed out while reading the clipboard image")
        except OSError as exc:
            raise ValueError("could not read the clipboard image: %s" % exc)
        if proc.returncode != 0:
            detail = proc.stderr.decode("utf-8", "replace").strip()
            raise ValueError(detail or "wl-paste could not read the clipboard image")
        data = proc.stdout
        if not data:
            raise ValueError("the clipboard image is empty")
        if len(data) > MAX_INPUT:
            raise ValueError("the clipboard image is too large (max 32 MB)")
        ext = _sniff(data)
        if not ext:
            raise ValueError(
                "the clipboard image is not PNG, JPEG, GIF, WebP or BMP"
            )
        return "bytes", (ext, data)

    path = _image_from_uri_list(types)
    if path:
        return "file", path
    return None


def clipboard_dir():
    """Folder holding copies of every image attached in the chat."""
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(
        os.path.expanduser("~"), ".local", "state"
    )
    return os.path.join(base, "hexin", "hexinagent", "clipboard")


def _ensure_folder():
    folder = clipboard_dir()
    try:
        os.makedirs(folder, mode=0o700, exist_ok=True)
        os.chmod(folder, 0o700)
    except OSError as exc:
        raise ValueError("could not save the pasted image: %s" % exc)
    return folder


def _new_target(folder, ext):
    return os.path.join(
        folder,
        "clip-%d-%06x.%s"
        % (time.time_ns(), random.randrange(1 << 24), ext),
    )


def cleanup_grace_seconds():
    """Return the protection window for newly written clip-* files."""
    raw = os.environ.get(CLEANUP_GRACE_ENV)
    if raw is not None:
        try:
            value = float(raw)
        except ValueError:
            value = -1.0
        if value >= 0:
            return value
    return CLEANUP_GRACE_SECONDS


@contextlib.contextmanager
def _writer_lock(folder):
    """Hold a shared lock while creating a clip-* file.

    Cleanup takes the same lock exclusively (non-blocking) so it either sees
    an active writer and skips the pass, or waits until the file is complete.
    If flock is unavailable the mtime grace window still prevents races.
    """
    fd = -1
    if fcntl is not None:
        try:
            path = os.path.join(folder, LOCK_NAME)
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(fd, fcntl.LOCK_SH)
        except OSError:
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass
            fd = -1
    try:
        yield
    finally:
        if fd >= 0:
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass


def _save_bytes(ext, data):
    folder = _ensure_folder()
    with _writer_lock(folder):
        path = _new_target(folder, ext)
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            try:
                with os.fdopen(fd, "wb") as handle:
                    handle.write(data)
            except Exception:
                try:
                    os.remove(path)
                except OSError:
                    pass
                raise
        except OSError as exc:
            raise ValueError("could not save the pasted image: %s" % exc)
    return path


def _copy_file(path):
    """Copy a picked or file-clipboard image into the persistent store."""
    source = os.path.realpath(os.path.expanduser(str(path or "").strip()))
    if not source or not os.path.isfile(source):
        raise ValueError("image file does not exist: %s" % (path,))
    folder = clipboard_dir()
    if os.path.dirname(source) == os.path.realpath(folder):
        return source
    try:
        size = os.path.getsize(source)
    except OSError as exc:
        raise ValueError("could not read image %s: %s" % (source, exc))
    if size <= 0:
        raise ValueError("image file is empty: %s" % source)
    if size > MAX_INPUT:
        raise ValueError("image file is too large (max 32 MB): %s" % source)
    try:
        with open(source, "rb") as head_file:
            head = head_file.read(16)
    except OSError as exc:
        raise ValueError("could not read image %s: %s" % (source, exc))
    ext = _sniff(head)
    if not ext:
        raise ValueError(
            "%s is not PNG, JPEG, GIF, WebP or BMP" % source
        )
    folder = _ensure_folder()
    with _writer_lock(folder):
        target = _new_target(folder, ext)
        fd = -1
        try:
            src = open(source, "rb")
            try:
                fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "wb") as dst:
                    fd = -1
                    shutil.copyfileobj(src, dst, 1024 * 1024)
            finally:
                src.close()
        except OSError as exc:
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass
            try:
                os.remove(target)
            except OSError:
                pass
            raise ValueError("could not save image %s: %s" % (source, exc))
        os.chmod(target, 0o600)
    return target


def _has_in_progress_marker(folder):
    """Honor an explicit in-progress marker if another process left one."""
    try:
        with os.scandir(folder) as entries:
            for entry in entries:
                if not entry.name.startswith(IN_PROGRESS_PREFIXES):
                    continue
                try:
                    if entry.is_file(follow_symlinks=False):
                        return True
                except OSError:
                    continue
    except OSError:
        pass
    return False


def _acquire_cleanup_lock(folder):
    """Take the writer-conflicting lock, or report an active writer.

    Returns (fd, allowed). fd is -1 when flock is unavailable or skipped.
    """
    if fcntl is None:
        return -1, True
    try:
        fd = os.open(
            os.path.join(folder, LOCK_NAME),
            os.O_RDWR | os.O_CREAT,
            0o600,
        )
    except OSError:
        # If the lock cannot be opened, do not risk deleting files blindly.
        return -1, False
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        try:
            os.close(fd)
        except OSError:
            pass
        return -1, False
    return fd, True


def _release_cleanup_lock(fd):
    if fd < 0:
        return
    try:
        if fcntl is not None:
            fcntl.flock(fd, fcntl.LOCK_UN)
    except OSError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass


def cleanup_unused(referenced_paths, grace_seconds=None, now=None):
    """Delete cached attachment copies not referenced by the given paths.

    Newly created clip-* files are protected for a grace window so a cleanup
    invoked while an import/paste is still delivering its path to the UI (or
    running standalone) cannot delete them. An active writer lock or marker
    skips the entire pass. Only files in our own clipboard folder are removed;
    original picked files elsewhere on disk are never touched.
    """
    folder = clipboard_dir()
    if not os.path.isdir(folder):
        return []
    if grace_seconds is None:
        grace_seconds = cleanup_grace_seconds()
    try:
        grace_seconds = max(0.0, float(grace_seconds))
    except (TypeError, ValueError):
        grace_seconds = CLEANUP_GRACE_SECONDS
    if _has_in_progress_marker(folder):
        return []
    lock_fd, allowed = _acquire_cleanup_lock(folder)
    if not allowed:
        return []
    try:
        if _has_in_progress_marker(folder):
            return []
        keep = set()
        if isinstance(referenced_paths, (list, tuple, set)):
            for raw in referenced_paths:
                if isinstance(raw, str) and raw.strip():
                    keep.add(os.path.realpath(os.path.expanduser(raw.strip())))
        now_value = time.time() if now is None else float(now)
        cutoff = now_value - grace_seconds
        removed = []
        try:
            with os.scandir(folder) as entries:
                for entry in entries:
                    if not entry.name.startswith("clip-"):
                        continue
                    try:
                        if not entry.is_file(follow_symlinks=False):
                            continue
                        path = os.path.realpath(entry.path)
                        if path in keep:
                            continue
                        info = entry.stat(follow_symlinks=False)
                        if grace_seconds > 0 and info.st_mtime > cutoff:
                            continue
                        os.remove(entry.path)
                        removed.append(entry.path)
                    except OSError:
                        pass
        except OSError:
            pass
        return removed
    finally:
        _release_cleanup_lock(lock_fd)


def _run_import(args):
    paths = list(args[1:])
    if not paths:
        sys.stderr.write("no image files given\n")
        return 1
    saved = []
    errors = []
    for raw in paths:
        try:
            saved.append(_copy_file(raw))
        except ValueError as exc:
            errors.append(str(exc))
    for path in saved:
        print(path)
    if errors:
        sys.stderr.write("\n".join(errors) + "\n")
        return 1
    return 0


def _run_cleanup():
    try:
        line = sys.stdin.readline()
        refs = json.loads(line) if line.strip() else []
        if not isinstance(refs, list):
            raise ValueError("expected a JSON list")
    except Exception as exc:  # noqa: BLE001
        sys.stderr.write("invalid cleanup payload: %s\n" % exc)
        return 1
    cleanup_unused(refs)
    return 0


def main(argv=None):
    args = list(argv or [])
    if args and args[0] == "--import":
        return _run_import(args)
    if args and args[0] == "--cleanup":
        return _run_cleanup()
    if args:
        sys.stderr.write("unknown arguments: %s\n" % " ".join(args))
        return 1

    try:
        result = pick_clipboard_image()
    except ValueError as exc:
        sys.stderr.write(str(exc) + "\n")
        return 1
    if result == "missing":
        return 4
    if result is None:
        return 3
    kind, value = result
    if kind == "file":
        try:
            print(_copy_file(value))
        except ValueError as exc:
            sys.stderr.write(str(exc) + "\n")
            return 1
        return 0
    try:
        print(_save_bytes(*value))
    except ValueError as exc:
        sys.stderr.write(str(exc) + "\n")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
