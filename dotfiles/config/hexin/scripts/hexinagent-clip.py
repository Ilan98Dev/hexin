#!/usr/bin/env python3
"""Export an image from the Wayland clipboard for HexinAgent attachments.

The chat composer calls this when Ctrl+V (or Shift+Insert) is pressed. Exit
codes tell the QML side whether to paste text normally:

  0  image saved; stdout is the file path
  3  the clipboard holds no supported image; paste text normally
  4  wl-paste is unavailable; paste text normally
  1  an image was found but could not be saved; stderr has the reason

Image data is written under the persistent agent state folder rather than a
cache, because chat history keeps the attachment paths and resends them on
later turns.
"""

import os
import random
import subprocess
import sys
import time
import urllib.parse

IMAGE_MIMES = (
    ("image/png", "png"),
    ("image/jpeg", "jpg"),
    ("image/webp", "webp"),
    ("image/gif", "gif"),
    ("image/bmp", "bmp"),
)
IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp"}
MAX_INPUT = 32 * 1024 * 1024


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


def _save_bytes(ext, data):
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(
        os.path.expanduser("~"), ".local", "state"
    )
    folder = os.path.join(base, "hexin", "hexinagent", "clipboard")
    try:
        os.makedirs(folder, mode=0o700, exist_ok=True)
        os.chmod(folder, 0o700)
        path = os.path.join(
            folder,
            "clip-%d-%06x.%s"
            % (time.time_ns(), random.randrange(1 << 24), ext),
        )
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


def main():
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
        print(value)
        return 0
    try:
        print(_save_bytes(*value))
    except ValueError as exc:
        sys.stderr.write(str(exc) + "\n")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
