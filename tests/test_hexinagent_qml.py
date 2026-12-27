#!/usr/bin/env python3
"""Guard rails for HexinAgent's history-dependent image cleanup."""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
QML = ROOT / "dotfiles/config/quickshell/hexin/services/HexinAgent.qml"


def function_body(source, name):
    match = re.search(r"function\s+%s\s*\([^)]*\)\s*\{" % re.escape(name), source)
    if not match:
        raise AssertionError("function %s not found" % name)
    start = match.end() - 1
    depth = 0
    in_string = None
    escaped = False
    i = start
    while i < len(source):
        ch = source[i]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == in_string:
                in_string = None
        elif ch in ("'", '"'):
            in_string = ch
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return source[start + 1:i]
        i += 1
    raise AssertionError("unclosed function %s" % name)


class HistoryCleanupSafeguardsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = QML.read_text()

    def test_unreadable_or_malformed_history_cannot_trigger_attachment_cleanup(self):
        # A failed FileView read must go to the failure handler, never through
        # loadHistory("") which would look like an empty conversation list.
        self.assertIn("onLoadFailed: error => root.loadHistoryFailed(error)", self.source)
        self.assertNotIn('onLoadFailed: root.loadHistory("")', self.source)

        failed = function_body(self.source, "loadHistoryFailed")
        self.assertIn("historyTrusted = false", failed)
        self.assertNotIn("scheduleAttachmentCleanup", failed)

        load = function_body(self.source, "loadHistory")
        self.assertIn("JSON.parse(json)", load)
        self.assertIn("historyTrusted = trusted", load)
        # Cleanup is only scheduled after the parsed history was accepted.
        self.assertEqual(load.count("scheduleAttachmentCleanup()"), 1)
        self.assertRegex(
            load,
            r"if\s*\(historyTrusted\)\s*\n\s*scheduleAttachmentCleanup\(\)",
        )

        schedule = function_body(self.source, "scheduleAttachmentCleanup")
        self.assertIn("if (!historyLoaded || !historyTrusted)", schedule)
        run = function_body(self.source, "runAttachmentCleanup")
        self.assertIn("if (!historyLoaded || !historyTrusted)", run)

    def test_unreadable_history_is_not_overwritten(self):
        failed = function_body(self.source, "loadHistoryFailed")
        self.assertIn("historyWritable = error === FileViewError.FileNotFound", failed)
        save = function_body(self.source, "saveHistory")
        self.assertIn("if (!historyLoaded || !historyWritable)", save)
        schedule = function_body(self.source, "scheduleHistorySave")
        self.assertIn("if (!historyLoaded || !historyWritable)", schedule)


if __name__ == "__main__":
    unittest.main()
