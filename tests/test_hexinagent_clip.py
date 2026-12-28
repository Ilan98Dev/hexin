#!/usr/bin/env python3
"""Tests for the Wayland clipboard image helper used by HexinAgent."""

import contextlib
import importlib.util
import io
import os
import pathlib
import stat
import tempfile
import time
import types
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
HELPER = ROOT / "dotfiles/config/hexin/scripts/hexinagent-clip.py"

spec = importlib.util.spec_from_file_location("hexinagent_clip", HELPER)
clip = importlib.util.module_from_spec(spec)
spec.loader.exec_module(clip)

PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32


class ClipboardHelperTests(unittest.TestCase):
    def run_main(self, fake_wl, args=None):
        out = io.StringIO()
        err = io.StringIO()
        with mock.patch.object(clip, "_wl", side_effect=fake_wl):
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = clip.main(args)
        return code, out.getvalue(), err.getvalue()

    def test_png_bytes_are_saved_with_private_permissions(self):
        seen = []

        def fake_wl(*args, timeout=15):
            seen.append(args)
            if args == ("--list-types",):
                return types.SimpleNamespace(
                    returncode=0,
                    stdout=b"text/plain\nimage/jpeg\nimage/png\n",
                    stderr=b"",
                )
            if args == ("--type", "image/png", "--no-newline"):
                return types.SimpleNamespace(returncode=0, stdout=PNG, stderr=b"")
            raise AssertionError("unexpected wl-paste call: %r" % (args,))

        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": tmp}):
                code, out, err = self.run_main(fake_wl)
            path = pathlib.Path(out.strip())
            self.assertEqual(code, 0)
            self.assertEqual(err, "")
            self.assertEqual(path.read_bytes(), PNG)
            self.assertEqual(path.parent, pathlib.Path(tmp) / "hexin/hexinagent/clipboard")
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
            self.assertEqual(path.suffix, ".png")
        self.assertIn(("--type", "image/png", "--no-newline"), seen)

    def test_no_image_means_try_text_paste(self):
        def fake_wl(*args, timeout=15):
            return types.SimpleNamespace(
                returncode=0, stdout=b"text/plain;charset=utf-8\n", stderr=b""
            )

        code, out, err = self.run_main(fake_wl)
        self.assertEqual(code, 3)
        self.assertEqual(out, "")
        self.assertEqual(err, "")

    def test_copied_image_file_is_saved_as_a_lasting_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            image = pathlib.Path(tmp) / "my photo.png"
            image.write_bytes(PNG)
            uri = image.as_uri().encode() + b"\r\n"
            state = pathlib.Path(tmp) / "state"

            def fake_wl(*args, timeout=15):
                if args == ("--list-types",):
                    return types.SimpleNamespace(
                        returncode=0, stdout=b"text/plain\ntext/uri-list\n", stderr=b""
                    )
                if args == ("--type", "text/uri-list", "--no-newline"):
                    return types.SimpleNamespace(returncode=0, stdout=uri, stderr=b"")
                raise AssertionError("unexpected wl-paste call: %r" % (args,))

            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                code, out, err = self.run_main(fake_wl)
                saved = pathlib.Path(out.strip())
                self.assertEqual(code, 0)
                self.assertEqual(err, "")
                self.assertEqual(saved.parent, state / "hexin/hexinagent/clipboard")
                self.assertEqual(saved.read_bytes(), PNG)
                self.assertEqual(stat.S_IMODE(saved.stat().st_mode), 0o600)
                self.assertNotEqual(saved, image)
                image.unlink()
                self.assertEqual(saved.read_bytes(), PNG)

    def test_unsupported_image_bytes_report_an_error(self):
        def fake_wl(*args, timeout=15):
            if args == ("--list-types",):
                return types.SimpleNamespace(returncode=0, stdout=b"image/png\n", stderr=b"")
            return types.SimpleNamespace(returncode=0, stdout=b"not an image", stderr=b"")

        code, out, err = self.run_main(fake_wl)
        self.assertEqual(code, 1)
        self.assertEqual(out, "")
        self.assertIn("not PNG, JPEG, GIF, WebP or BMP", err)

    def test_import_copies_picked_images_into_persistent_store(self):
        with tempfile.TemporaryDirectory() as tmp:
            picked = pathlib.Path(tmp) / "picked.png"
            picked.write_bytes(PNG)
            bad = pathlib.Path(tmp) / "notes.txt"
            bad.write_text("not an image")
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                code, out, err = self.run_main(None, ["--import", str(picked), str(bad)])
                saved = pathlib.Path(out.strip())
                self.assertEqual(code, 1)
                self.assertIn("not PNG, JPEG, GIF, WebP or BMP", err)
                self.assertEqual(saved.parent, state / "hexin/hexinagent/clipboard")
                self.assertEqual(saved.read_bytes(), PNG)
                self.assertEqual(stat.S_IMODE(saved.stat().st_mode), 0o600)
                picked.unlink()
                self.assertEqual(saved.read_bytes(), PNG)

    def _age(self, path, seconds=120):
        stamp = 1_000_000_000.0
        os.utime(path, (stamp, stamp))
        # Also test against a concrete "now" far after the stamp when needed.
        return stamp

    def test_cleanup_removes_stale_unused_copies_but_keeps_referenced_and_user_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            outside = pathlib.Path(tmp) / "original.png"
            outside.write_bytes(PNG)
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                keep = pathlib.Path(clip._save_bytes("png", PNG))
                drop = pathlib.Path(clip._save_bytes("png", PNG))
                self._age(keep)
                self._age(drop)
                removed = clip.cleanup_unused([str(keep), str(outside)])
                self.assertEqual(removed, [str(drop)])
                self.assertTrue(keep.exists())
                self.assertTrue(outside.exists())
                self.assertFalse(drop.exists())

    def test_cleanup_skips_fresh_unreferenced_copies_within_grace_window(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                fresh = pathlib.Path(clip._save_bytes("png", PNG))
                # A standalone cleanup running right after a paste/import must
                # not remove the path the composer has not received yet.
                self.assertEqual(clip.cleanup_unused([]), [])
                self.assertTrue(fresh.exists())

                # Once the file is older than the grace window it is removed.
                stamp = time.time() - clip.CLEANUP_GRACE_SECONDS - 30
                os.utime(fresh, (stamp, stamp))
                self.assertEqual(clip.cleanup_unused([]), [str(fresh)])
                self.assertFalse(fresh.exists())

    def test_cleanup_grace_window_is_configurable(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {
                "XDG_STATE_HOME": str(state),
                "HEXINAGENT_CLEANUP_GRACE_SECONDS": "0",
            }):
                fresh = pathlib.Path(clip._save_bytes("png", PNG))
                self.assertEqual(clip.cleanup_unused([]), [str(fresh)])
                self.assertFalse(fresh.exists())

    def test_cleanup_skips_when_in_progress_marker_or_lock_is_active(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                stale = pathlib.Path(clip._save_bytes("png", PNG))
                self._age(stale)
                folder = stale.parent

                marker = folder / ".in-progress"
                marker.write_text("import\n")
                self.assertEqual(clip.cleanup_unused([], now=1_100_000_000.0), [])
                self.assertTrue(stale.exists())
                marker.unlink()

                # An active writer holding the shared lock also blocks cleanup.
                lock_file = folder / clip.LOCK_NAME
                fd = os.open(str(lock_file), os.O_RDWR | os.O_CREAT, 0o600)
                held = False
                try:
                    if clip.fcntl is not None:
                        clip.fcntl.flock(fd, clip.fcntl.LOCK_SH)
                        held = True
                        self.assertEqual(
                            clip.cleanup_unused([], now=1_100_000_000.0), []
                        )
                        self.assertTrue(stale.exists())
                finally:
                    if held:
                        clip.fcntl.flock(fd, clip.fcntl.LOCK_UN)
                    os.close(fd)

                self.assertEqual(
                    clip.cleanup_unused([], now=1_100_000_000.0), [str(stale)]
                )
                self.assertFalse(stale.exists())

    def test_cleanup_cli_reads_referenced_paths_from_stdin(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                keep = clip._save_bytes("png", PNG)
                drop = clip._save_bytes("png", PNG)
                stamp = time.time() - clip.CLEANUP_GRACE_SECONDS - 30
                os.utime(drop, (stamp, stamp))
                out = io.StringIO()
                err = io.StringIO()
                with mock.patch.object(clip.sys, "stdin", io.StringIO('["%s"]\n' % keep)):
                    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                        code = clip.main(["--cleanup"])
                self.assertEqual(code, 0)
                self.assertTrue(pathlib.Path(keep).exists())
                self.assertFalse(pathlib.Path(drop).exists())

    def test_cleanup_cli_skips_fresh_unreferenced_copies(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = pathlib.Path(tmp) / "state"
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(state)}):
                fresh = clip._save_bytes("png", PNG)
                out = io.StringIO()
                err = io.StringIO()
                with mock.patch.object(clip.sys, "stdin", io.StringIO("[]\n")):
                    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                        code = clip.main(["--cleanup"])
                self.assertEqual(code, 0)
                self.assertTrue(pathlib.Path(fresh).exists())

    def test_missing_wl_paste_returns_missing_code(self):
        def fake_wl(*args, timeout=15):
            raise FileNotFoundError("wl-paste")

        code, out, err = self.run_main(fake_wl)
        self.assertEqual(code, 4)
        self.assertEqual(out, "")
        self.assertEqual(err, "")


if __name__ == "__main__":
    unittest.main()
