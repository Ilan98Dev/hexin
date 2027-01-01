#!/usr/bin/env python3
"""Tests for HexinAgent FastAct: validation, permissions, cancellation, metrics."""

import importlib.util
import json
import os
import pathlib
import socket
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
DAEMON = ROOT / "dotfiles/config/hexin/scripts/hexinagentd.py"

spec = importlib.util.spec_from_file_location("hexinagentd", DAEMON)
daemon = importlib.util.module_from_spec(spec)
spec.loader.exec_module(daemon)


class ValidationTests(unittest.TestCase):
    def test_accepts_valid_sequence_and_applies_defaults(self):
        ok, error, normalized = daemon.validate_run_actions({
            "actions": [
                {"action": "move", "x": 10, "y": 20},
                {"action": "click", "x": 10, "y": 20, "button": "right", "count": 2},
                {"action": "scroll", "direction": "up", "amount": 5},
                {"action": "drag", "from_x": 1, "from_y": 2, "to_x": 30, "to_y": 40},
                {"action": "type", "text": "Hello, World!\n"},
                {"action": "key", "keys": "ctrl+shift+t"},
                {"action": "key", "keys": ["ctrl", "c"], "mode": "down"},
                {"action": "wait", "seconds": 0.1},
                {"action": "screenshot", "region": "0,0 100x100", "expect": "changed",
                 "sensitive": True},
            ],
            "timeout": 12,
        })
        self.assertTrue(ok, error)
        self.assertEqual(error, "")
        self.assertEqual(normalized["timeout"], 12.0)
        actions = normalized["actions"]
        self.assertEqual(len(actions), 9)
        self.assertEqual(actions[1]["button"], "right")
        self.assertEqual(actions[2]["direction"], "up")
        self.assertEqual(actions[3]["button"], "left")
        self.assertEqual(actions[3]["duration"], 0.35)
        self.assertEqual(actions[5]["keys"], "ctrl+shift+t")
        self.assertEqual(actions[5]["mode"], "tap")
        self.assertEqual(actions[6]["mode"], "down")
        self.assertEqual(actions[7]["seconds"], 0.1)
        self.assertEqual(actions[8]["expect"], "changed")
        self.assertTrue(actions[8]["sensitive"])
        self.assertTrue(daemon.run_actions_sensitive(actions))

    def test_defaults_for_optional_values(self):
        ok, error, normalized = daemon.validate_run_actions({
            "actions": [
                {"action": "click"},
                {"action": "scroll"},
                {"action": "wait"},
                {"action": "screenshot"},
            ]
        })
        self.assertTrue(ok, error)
        actions = normalized["actions"]
        self.assertEqual(normalized["timeout"], daemon.FASTACT_DEFAULT_TIMEOUT)
        self.assertEqual(actions[0]["button"], "left")
        self.assertEqual(actions[0]["count"], 1)
        self.assertEqual(actions[1]["direction"], "down")
        self.assertEqual(actions[1]["amount"], 3)
        self.assertEqual(actions[2]["seconds"], 0.5)
        self.assertNotIn("expect", actions[3])
        self.assertFalse(daemon.run_actions_sensitive(actions))

    def test_rejects_malformed_and_unsupported_actions(self):
        cases = [
            ("not an object", "must be an object"),
            ({}, "non-empty list"),
            ({"actions": []}, "non-empty list"),
            ({"actions": [{"action": "bogus"}]}, "unsupported action"),
            ({"actions": [{"action": "move", "x": 1}]}, "y are required"),
            ({"actions": [{"action": "move", "x": True, "y": 1}]}, "must be an integer"),
            ({"actions": [{"action": "move", "x": -1, "y": 1}]}, "out of range"),
            ({"actions": [{"action": "move", "x": 1, "y": 1, "extra": 1}]}, "unsupported field"),
            ({"actions": [{"action": "click", "x": 1}]}, "both x and y"),
            ({"actions": [{"action": "click", "button": "side"}]}, "left, right or middle"),
            ({"actions": [{"action": "click", "count": 9}]}, "between 1 and 5"),
            ({"actions": [{"action": "scroll", "direction": "diagonal"}]}, "up, down, left or right"),
            ({"actions": [{"action": "drag", "to_x": 1}]}, "to_y are required"),
            ({"actions": [{"action": "drag", "to_x": 1, "to_y": 2, "duration": 9}]},
             "between 0.05 and 3"),
            ({"actions": [{"action": "type", "text": ""}]}, "text is required"),
            ({"actions": [{"action": "type", "text": "héllo"}]}, "unsupported character"),
            ({"actions": [{"action": "key", "keys": "not-a-key"}]}, "unknown key name"),
            ({"actions": [{"action": "key", "keys": "enter", "mode": "sideways"}]},
             "tap, down or up"),
            ({"actions": [{"action": "key", "keys": "enter", "repeat": 40}]}, "between 1 and 20"),
            ({"actions": [{"action": "key", "keys": "enter", "mode": "down", "repeat": 2}]},
             "mode tap"),
            ({"actions": [{"action": "wait", "seconds": 99}]}, "between 0 and 30"),
            ({"actions": [{"action": "screenshot", "region": "bad"}]}, "region must look like"),
            ({"actions": [{"action": "screenshot", "monitor": "bad mon"}]}, "invalid characters"),
            ({"actions": [{"action": "screenshot", "expect": "maybe"}]}, "changed"),
            ({"actions": [{"action": "click", "sensitive": "yes"}]}, "sensitive must be true or false"),
            ({"actions": [{"action": "move", "x": 1, "y": 1}], "timeout": 999}, "timeout must be"),
            ({"actions": [{"action": "move", "x": 1, "y": 1}], "extra": 1}, "unsupported field"),
            ({"actions": [{"action": "move", "x": 1, "y": 1}] * (daemon.FASTACT_MAX_ACTIONS + 1)},
             "too many actions"),
        ]
        for args, needle in cases:
            ok, error, normalized = daemon.validate_run_actions(args)
            self.assertFalse(ok, args)
            self.assertIn(needle, error, args)
            self.assertIsNone(normalized)

    def test_tool_rejects_invalid_without_touching_the_service(self):
        called = []
        original = daemon._fastact_execute
        daemon._fastact_execute = lambda *a, **k: called.append(a) or {}
        try:
            ok, output = daemon.tool_run_actions({"actions": [{"action": "bogus"}]})
        finally:
            daemon._fastact_execute = original
        self.assertFalse(ok)
        self.assertIn("Refused", output)
        self.assertEqual(called, [])

    def test_feature_and_approval_maps_include_run_actions(self):
        self.assertEqual(daemon.FEATURE_TOOLS.get("run_actions"), "mouse")
        self.assertEqual(daemon.APPROVAL_CATEGORIES.get("run_actions"), "input")
        self.assertFalse(daemon.approval_required("run_actions", {}))
        self.assertTrue(daemon.approval_required("run_actions", {"input": True}))
        names = [tool["name"] for tool in daemon.enabled_tools({
            "projects": False, "commands": False, "files": False,
            "packages": False, "web": False, "screenshots": False,
            "mouse": False,
        })]
        self.assertNotIn("run_actions", names)
        names = [tool["name"] for tool in daemon.enabled_tools({})]
        self.assertIn("run_actions", names)


class FastActPermissionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.env = mock.patch.dict(os.environ, {"XDG_STATE_HOME": self.tmp.name})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.original = {
            "http_json": daemon.http_json,
            "run_tool": daemon.run_tool,
            "send": daemon.send,
            "sleep": daemon.time.sleep,
            "await_approval": daemon.await_approval,
        }
        self.events = []
        self.runs = []
        self.approvals = []
        daemon.send = lambda obj: self.events.append(obj) or True
        daemon.time.sleep = lambda _seconds: None
        daemon.clear_cancelled("fastact-test")

    def tearDown(self):
        for name, value in self.original.items():
            setattr(daemon, name, value)
        daemon.clear_cancelled("fastact-test")

    def _provider_responses(self, tool_name, args):
        responses = [
            {"choices": [{"message": {
                "content": "",
                "tool_calls": [{
                    "id": "call_1",
                    "type": "function",
                    "function": {"name": tool_name, "arguments": json.dumps(args)},
                }],
            }}]},
            {"choices": [{"message": {"content": "All done."}}]},
        ]
        daemon.http_json = lambda *a, **k: responses.pop(0)

    def _request(self, features=None, approvals=None):
        return {
            "type": "agent",
            "id": "fastact-test",
            "enabled": True,
            "kind": "openai",
            "baseUrl": "https://example.test/v1",
            "apiKey": "key",
            "model": "m",
            "messages": [{"role": "user", "content": "do it"}],
            "features": features or {},
            "approvals": approvals or {},
        }

    def _run_tool_fake(self, name, args):
        self.runs.append((name, args))
        return True, "ok", None

    def _events(self, kind):
        return [e for e in self.events if e.get("type") == kind]

    def test_feature_off_refuses_run_actions_before_approval(self):
        self._provider_responses("run_actions", {"actions": [{"action": "click", "x": 1, "y": 2}]})

        def forbidden(*_a, **_k):
            raise AssertionError("a disabled feature must not ask for approval")

        daemon.await_approval = forbidden
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request(features={"mouse": False}))
        self.assertEqual(self.runs, [])
        refusals = [e for e in self._events("tool") if not e.get("ok")]
        self.assertEqual(len(refusals), 1)
        self.assertIn("turned off", refusals[0]["output"])

    def test_non_sensitive_batch_runs_without_approval_by_default(self):
        self._provider_responses("run_actions", {"actions": [{"action": "click", "x": 1, "y": 2}]})

        def forbidden(*_a, **_k):
            raise AssertionError("input runs without approval by default")

        daemon.await_approval = forbidden
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request())
        self.assertEqual(self.runs[0][0], "run_actions")
        self.assertEqual(self._events("approval"), [])

    def test_input_approval_switch_asks_and_denial_skips_execution(self):
        self._provider_responses("run_actions", {"actions": [{"action": "key", "keys": "ctrl+c"}]})

        def decline(request_id, call_id, name, args):
            self.approvals.append((call_id, name))
            return False

        daemon.await_approval = decline
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request(approvals={"input": True}))
        self.assertEqual(self.approvals, [("call_1", "run_actions")])
        self.assertEqual(self.runs, [])
        denied = [e for e in self._events("tool") if e.get("denied")]
        self.assertEqual(len(denied), 1)

    def test_sensitive_step_always_requires_approval(self):
        args = {"actions": [
            {"action": "click", "x": 1, "y": 2},
            {"action": "type", "text": "hunter2", "sensitive": True},
        ]}
        self._provider_responses("run_actions", args)

        def decline(request_id, call_id, name, args):
            self.approvals.append((call_id, name, args))
            return False

        daemon.await_approval = decline
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request(approvals={"input": False}))
        self.assertEqual(len(self.approvals), 1)
        self.assertEqual(self.approvals[0][0:2], ("call_1", "run_actions"))
        self.assertTrue(daemon.run_actions_sensitive(self.approvals[0][2]["actions"]))
        self.assertEqual(self.runs, [])

    def test_invalid_sequence_is_refused_without_listing_approval(self):
        self._provider_responses("run_actions", {"actions": [{"action": "move", "x": 1}]})

        def forbidden(*_a, **_k):
            raise AssertionError("invalid actions must be refused before approval")

        daemon.await_approval = forbidden
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request())
        self.assertEqual(self.runs, [])
        refusals = [e for e in self._events("tool") if not e.get("ok")]
        self.assertEqual(len(refusals), 1)
        self.assertIn("Refused", refusals[0]["output"])
        self.assertIn("y are required", refusals[0]["output"])

    def test_agent_emits_metrics_with_fastact_timings(self):
        fake_result = {
            "ok": True,
            "status": "completed",
            "totalMs": 12.5,
            "engine": "fastact-rs",
            "results": [
                {"index": 0, "action": "click", "ok": True, "detail": "clicked",
                 "dispatchMs": 0.4, "inputMs": 8.0, "screenshotMs": 0.0, "totalMs": 8.4},
                {"index": 1, "action": "screenshot", "ok": True, "detail": "shot",
                 "dispatchMs": 0.2, "inputMs": 0.0, "screenshotMs": 3.5, "totalMs": 3.7},
            ],
            "screenshots": [],
            "lastScreenshot": "",
        }
        self._provider_responses("run_actions", {"actions": [
            {"action": "click", "x": 1, "y": 2},
            {"action": "screenshot"},
        ]})
        original_execute = daemon._fastact_execute
        daemon._fastact_execute = lambda *a, **k: fake_result
        try:
            daemon.handle_agent(self._request())
        finally:
            daemon._fastact_execute = original_execute
        metrics = self._events("metrics")
        self.assertEqual(len(metrics), 1)
        m = metrics[0]
        self.assertEqual(m["id"], "fastact-test")
        self.assertGreaterEqual(m["aiInferenceMs"], 0.0)
        self.assertEqual(m["aiSteps"], 2)
        self.assertGreaterEqual(m["totalTaskMs"], m["aiInferenceMs"])
        self.assertEqual(m["fastact"]["batches"], 1)
        self.assertEqual(m["fastact"]["actions"], 2)
        self.assertAlmostEqual(m["fastact"]["dispatchMs"], 0.6)
        self.assertAlmostEqual(m["fastact"]["inputMs"], 8.0)
        self.assertAlmostEqual(m["fastact"]["screenshotMs"], 3.5)
        self.assertAlmostEqual(m["fastact"]["totalMs"], 12.5)
        log = pathlib.Path(self.tmp.name) / "hexin" / "agent-metrics.jsonl"
        self.assertTrue(log.is_file())
        self.assertIn("totalTaskMs", log.read_text())


class _FakeFastActServer(threading.Thread):
    def __init__(self, path):
        super().__init__(daemon=True)
        self.path = path
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.bind(path)
        self.sock.listen(5)
        self.ready = threading.Event()
        self.cancel_seen = threading.Event()
        self.cancelled_id = None

    def run(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(conn,), daemon=True).start()

    def _serve(self, conn):
        try:
            data = conn.recv(65536)
            if not data:
                return
            req = json.loads(data.decode().split("\n", 1)[0])
            if req.get("type") == "run":
                self.ready.set()
                self.cancel_seen.wait(3)
                result = {
                    "ok": False,
                    "id": req.get("id"),
                    "status": "cancelled",
                    "error": "Cancelled by the user.",
                    "results": [],
                    "screenshots": [],
                    "lastScreenshot": "",
                    "totalMs": 1.0,
                    "engine": "fastact-rs",
                }
                conn.sendall((json.dumps(result) + "\n").encode())
            elif req.get("type") == "cancel":
                self.cancelled_id = req.get("id")
                self.cancel_seen.set()
                conn.sendall((json.dumps({"ok": True, "cancelled": True}) + "\n").encode())
        finally:
            try:
                conn.close()
            except OSError:
                pass


class CancellationTests(unittest.TestCase):
    def test_cancel_is_forwarded_to_the_service(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = os.path.join(tmp.name, "fastact.sock")
        server = _FakeFastActServer(path)
        server.start()
        self.addCleanup(server.sock.close)
        with mock.patch.dict(os.environ, {"HEXIN_FASTACT_SOCKET": path}):
            daemon.clear_cancelled("cancel-test")
            result = {}

            def run_tool():
                daemon._tool_ctx.request_id = "cancel-test"
                result["value"] = daemon.tool_run_actions(
                    {"actions": [{"action": "wait", "seconds": 5}], "timeout": 10}
                )

            worker = threading.Thread(target=run_tool)
            worker.start()
            self.assertTrue(server.ready.wait(3), "fake service did not receive the batch")
            daemon.mark_cancelled("cancel-test")
            worker.join(5)
            daemon.clear_cancelled("cancel-test")
            self.assertFalse(worker.is_alive())
            self.assertTrue(server.cancel_seen.wait(3), "cancel was not sent to the service")
            self.assertTrue(str(server.cancelled_id or "").startswith("fa-"))
            ok, output, image = result["value"]
            self.assertFalse(ok)
            self.assertIn("cancelled", output)
            self.assertIsNone(image)


class LocalFallbackTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.original = {
            "tool_mouse_move": daemon.tool_mouse_move,
            "tool_mouse_click": daemon.tool_mouse_click,
            "tool_keyboard_type": daemon.tool_keyboard_type,
        }
        daemon.tool_mouse_move = lambda args: (self.calls.append(("move", args)) or (True, "moved"))
        daemon.tool_mouse_click = lambda args: (self.calls.append(("click", args)) or (True, "clicked"))
        daemon.tool_keyboard_type = lambda args: (self.calls.append(("type", args)) or (True, "typed"))

    def tearDown(self):
        for name, value in self.original.items():
            setattr(daemon, name, value)

    def test_local_fallback_runs_sequence_and_reports_timings(self):
        ok, err, normalized = daemon.validate_run_actions({"actions": [
            {"action": "click", "x": 1, "y": 2},
            {"action": "type", "text": "hi"},
            {"action": "move", "x": 3, "y": 4},
        ]})
        self.assertTrue(ok, err)
        result = daemon._fastact_local("", normalized["actions"], 5.0)
        self.assertTrue(result["ok"])
        self.assertEqual(result["status"], "completed")
        self.assertEqual(result["engine"], "fastact-py")
        self.assertEqual(len(result["results"]), 3)
        self.assertEqual([c[0] for c in self.calls], ["click", "type", "move"])
        for entry in result["results"]:
            self.assertIn("dispatchMs", entry)
            self.assertIn("inputMs", entry)
            self.assertIn("screenshotMs", entry)
            self.assertIn("totalMs", entry)

    def test_local_fallback_honours_cancellation_and_timeout(self):
        ok, _err, normalized = daemon.validate_run_actions({"actions": [
            {"action": "move", "x": 1, "y": 1},
            {"action": "move", "x": 2, "y": 2},
        ]})
        self.assertTrue(ok)
        daemon._tool_ctx.request_id = "fallback-cancel"
        daemon.clear_cancelled("fallback-cancel")
        original_click = daemon.tool_mouse_move

        def cancel_after_first(args):
            self.calls.append(("move", args))
            daemon.mark_cancelled("fallback-cancel")
            return True, "moved"

        daemon.tool_mouse_move = cancel_after_first
        try:
            result = daemon._fastact_local("fallback-cancel", normalized["actions"], 5.0)
        finally:
            daemon.tool_mouse_move = original_click
            daemon.clear_cancelled("fallback-cancel")
        self.assertFalse(result["ok"])
        self.assertEqual(result["status"], "cancelled")
        self.assertEqual(len(result["results"]), 1)

        started = time.monotonic()
        result = daemon._fastact_local("", [{"action": "wait", "seconds": 5}], 0.1)
        self.assertLess(time.monotonic() - started, 2.0)
        self.assertEqual(result["status"], "timeout")


if __name__ == "__main__":
    unittest.main()
