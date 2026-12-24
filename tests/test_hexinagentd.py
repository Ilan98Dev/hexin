#!/usr/bin/env python3
"""Regression tests for HexinAgent's tools, approvals, images and reasoning."""

import base64
import importlib.util
import json
import pathlib
import struct
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
DAEMON = ROOT / "dotfiles/config/hexin/scripts/hexinagentd.py"

spec = importlib.util.spec_from_file_location("hexinagentd", DAEMON)
daemon = importlib.util.module_from_spec(spec)
spec.loader.exec_module(daemon)


DDG_CHALLENGE = b"""<!DOCTYPE html><html><head><title>DuckDuckGo</title></head>
<body>Unfortunately, bots use DuckDuckGo too. Please complete the following
challenge. Select all squares containing a duck. captcha</body></html>"""

DDG_RESULTS = b"""<html><body>
<a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage">Example <b>Page</b></a>
<a class="result__snippet">An example snippet &amp; details</a>
</body></html>"""

SEZNAM_RESULTS = """<html><body>
<div><h3 class="x"><a data-e-a="heading" href="https://ryoku.dev/">
<span><b>Ryoku</b> 1.0 desktop</span></a></h3>
<div><div class="e69e8d"><span>Ryoku <b>snippet</b> &amp; description</span></div></div></div>
<div><h3 class="x"><a href="https://example.org/guide" data-e-a="heading">
Second result</a></h3><div class="e69e8d">Second snippet</div></div>
</body></html>""".encode()

SEZNAM_EMPTY = b"""<html><body><p>No results found.</p></body></html>"""


class FakeResponse:
    def __init__(self, pages, calls):
        self.pages = pages
        self.calls = calls

    def __call__(self, url, timeout=30):
        self.calls.append(url)
        if "duckduckgo" in url:
            return self.pages["ddg"], "text/html; charset=UTF-8"
        if "seznam" in url:
            return self.pages["seznam"], "text/html; charset=UTF-8"
        raise AssertionError("unexpected URL: " + url)


class WebSearchTests(unittest.TestCase):
    def setUp(self):
        self.original_http_get = daemon._http_get

    def tearDown(self):
        daemon._http_get = self.original_http_get

    def test_duckduckgo_results_parse(self):
        daemon._http_get = FakeResponse({"ddg": DDG_RESULTS, "seznam": SEZNAM_EMPTY}, [])
        ok, output = daemon.tool_web_search({"query": "example"})
        self.assertTrue(ok)
        self.assertIn("Search: example", output)
        self.assertIn("Example Page", output)
        self.assertIn("https://example.com/page", output)
        self.assertIn("An example snippet & details", output)

    def test_falls_back_to_seznam_when_duckduckgo_is_blocked(self):
        calls = []
        daemon._http_get = FakeResponse(
            {"ddg": DDG_CHALLENGE, "seznam": SEZNAM_RESULTS}, calls
        )
        ok, output = daemon.tool_web_search({"query": "ryoku hyperion"})
        self.assertTrue(ok)
        self.assertEqual(len(calls), 2)
        self.assertIn("Search: ryoku hyperion", output)
        self.assertIn("Ryoku 1.0 desktop", output)
        self.assertIn("https://ryoku.dev/", output)
        self.assertIn("Ryoku snippet & description", output)
        self.assertIn("Second result", output)
        self.assertNotIn("No results", output)

    def test_reports_all_provider_failures(self):
        daemon._http_get = FakeResponse(
            {"ddg": DDG_CHALLENGE, "seznam": SEZNAM_EMPTY}, []
        )
        ok, output = daemon.tool_web_search({"query": "nothing here"})
        self.assertTrue(ok)
        self.assertIn("No results for 'nothing here'", output)
        self.assertIn("DuckDuckGo: blocked by a bot challenge", output)
        self.assertIn("Seznam: no results", output)

    def test_both_provider_connection_errors_return_failure(self):
        def unreachable(url, timeout=30):
            raise OSError("network unreachable")

        daemon._http_get = unreachable
        ok, output = daemon.tool_web_search({"query": "ryoku"})
        self.assertFalse(ok)
        self.assertIn("Web search failed", output)
        self.assertIn("DuckDuckGo", output)
        self.assertIn("Seznam", output)
        self.assertNotIn("No results", output)

    def test_one_provider_error_still_uses_the_other(self):
        def mixed(url, timeout=30):
            if "duckduckgo" in url:
                raise OSError("connection reset")
            return SEZNAM_RESULTS, "text/html; charset=UTF-8"

        daemon._http_get = mixed
        ok, output = daemon.tool_web_search({"query": "ryoku"})
        self.assertTrue(ok)
        self.assertIn("Ryoku 1.0 desktop", output)

    def test_missing_query_is_rejected(self):
        ok, output = daemon.tool_web_search({"query": "  "})
        self.assertFalse(ok)
        self.assertEqual(output, "query is required")


def fake_png(width=640, height=480):
    """Minimal bytes the daemon can sniff/size without decoding pixels."""
    return (b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR"
            + struct.pack(">II", width, height) + b"\x08\x02\x00\x00\x00")


class ApprovalPolicyTests(unittest.TestCase):
    def test_defaults_keep_command_file_project_approval_and_allow_input(self):
        for name in ("run_command", "write_file", "edit_file", "create_project"):
            self.assertTrue(daemon.approval_required(name, {}), name)
        for name in ("mouse_click", "mouse_drag", "keyboard_type", "keyboard_key"):
            self.assertFalse(daemon.approval_required(name, {}), name)
        for name in ("read_file", "list_dir", "search_files", "fetch_url",
                     "web_search", "screenshot", "mouse_move", "mouse_scroll"):
            self.assertFalse(daemon.approval_required(name, {}), name)

    def test_approvals_map_can_toggle_each_category(self):
        self.assertFalse(daemon.approval_required("run_command", {"commands": False}))
        self.assertFalse(daemon.approval_required("write_file", {"files": False}))
        self.assertFalse(daemon.approval_required("create_project", {"projects": False}))
        self.assertTrue(daemon.approval_required("mouse_click", {"input": True}))
        self.assertTrue(daemon.approval_required("keyboard_type", {"input": True}))
        self.assertFalse(daemon.approval_required("mouse_click", {"input": False}))
        # Missing categories use their own defaults, not other entries.
        self.assertTrue(daemon.approval_required("run_command", {"input": False}))
        self.assertFalse(daemon.approval_required("keyboard_key", {"commands": True}))


class PlanToolTests(unittest.TestCase):
    def test_normalizes_statuses_and_formats_progress(self):
        steps = daemon.normalize_plan_steps({"steps": [
            {"title": "  Read   the files ", "status": "done"},
            {"title": "Write the change", "status": "working"},
            {"title": "Run tests", "status": "todo"},
        ]})
        self.assertEqual(steps, [
            {"title": "Read the files", "status": "completed"},
            {"title": "Write the change", "status": "in_progress"},
            {"title": "Run tests", "status": "pending"},
        ])
        ok, output = daemon.tool_update_plan({"steps": steps})
        self.assertTrue(ok)
        self.assertIn("Task list updated (1/3 completed):", output)
        self.assertIn("1. [x] Read the files", output)
        self.assertIn("2. [~] Write the change", output)
        self.assertIn("3. [ ] Run tests", output)

    def test_rejects_empty_and_multiple_active_steps(self):
        for args, needle in (
            ({}, "non-empty list"),
            ({"steps": []}, "non-empty list"),
            ({"steps": [{"title": "  ", "status": "pending"}]}, "non-empty title"),
            ({"steps": [{"title": "x", "status": "sideways"}]}, "invalid status"),
            ({"steps": [
                {"title": "a", "status": "in_progress"},
                {"title": "b", "status": "in_progress"},
            ]}, "only one step"),
        ):
            ok, output = daemon.tool_update_plan(args)
            self.assertFalse(ok, args)
            self.assertIn(needle, output)

    def test_plan_tool_is_always_available(self):
        names = [t["name"] for t in daemon.enabled_tools({
            "projects": False, "commands": False, "files": False,
            "packages": False, "web": False, "screenshots": False,
            "mouse": False,
        })]
        self.assertIn("update_plan", names)
        self.assertFalse(daemon.approval_required("update_plan", {"commands": True}))


class ImageAttachmentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.png = pathlib.Path(self.tmp.name) / "picture.png"
        self.png.write_bytes(fake_png(800, 600))

    def test_openai_messages_use_image_url_content(self):
        wire = daemon.prepare_messages("openai", [{
            "role": "user",
            "content": "What is in this picture?",
            "attachments": [str(self.png)],
        }])
        self.assertEqual(len(wire), 1)
        blocks = wire[0]["content"]
        self.assertIsInstance(blocks, list)
        self.assertEqual(blocks[0], {"type": "text", "text": "What is in this picture?"})
        self.assertEqual(blocks[1]["type"], "image_url")
        self.assertTrue(blocks[1]["image_url"]["url"].startswith("data:image/png;base64,"))
        encoded = blocks[1]["image_url"]["url"].split(",", 1)[1]
        self.assertEqual(base64.b64decode(encoded), fake_png(800, 600))

    def test_anthropic_messages_use_base64_image_blocks(self):
        wire = daemon.prepare_messages("anthropic", [{
            "role": "user",
            "content": "",
            "attachments": [str(self.png)],
        }])
        blocks = wire[0]["content"]
        self.assertEqual(len(blocks), 1)
        self.assertEqual(blocks[0]["type"], "image")
        self.assertEqual(blocks[0]["source"]["type"], "base64")
        self.assertEqual(blocks[0]["source"]["media_type"], "image/png")
        self.assertEqual(
            base64.b64decode(blocks[0]["source"]["data"]), fake_png(800, 600)
        )

    def test_history_without_attachments_stays_plain_strings(self):
        wire = daemon.prepare_messages("openai", [
            {"role": "user", "content": "hello"},
            {"role": "assistant", "content": "hi"},
        ])
        self.assertEqual(wire, [
            {"role": "user", "content": "hello"},
            {"role": "assistant", "content": "hi"},
        ])

    def test_unavailable_attachments_do_not_block_later_turns(self):
        text = pathlib.Path(self.tmp.name) / "notes.txt"
        text.write_text("not an image")
        missing = pathlib.Path(self.tmp.name) / "missing.png"
        wire = daemon.prepare_messages("openai", [
            {
                "role": "user",
                "content": "look",
                "attachments": [str(text)],
            },
            {
                "role": "user",
                "content": "and this",
                "attachments": [str(self.png), str(missing)],
            },
            {"role": "user", "content": "plain follow-up"},
        ])
        self.assertEqual(len(wire), 3)
        self.assertEqual(wire[0]["role"], "user")
        self.assertIn("look", wire[0]["content"])
        self.assertIn("attachment unavailable", wire[0]["content"])
        self.assertIn("notes.txt", wire[0]["content"])
        blocks = wire[1]["content"]
        self.assertIsInstance(blocks, list)
        self.assertTrue(any(b.get("type") == "image_url" for b in blocks))
        text_blocks = "\n".join(
            b.get("text", "") for b in blocks if b.get("type") == "text"
        )
        self.assertIn("and this", text_blocks)
        self.assertIn("missing.png", text_blocks)
        self.assertEqual(wire[2], {"role": "user", "content": "plain follow-up"})


class ReasoningTests(unittest.TestCase):
    def test_openai_reasoning_fields_and_think_tags(self):
        response = {
            "choices": [{
                "message": {
                    "content": "Final answer",
                    "reasoning_content": "Checked the file.",
                    "reasoning": "Checked the file.",  # duplicate is merged
                    "reasoning_details": [{"text": "Considered options."}],
                }
            }]
        }
        with mock.patch.object(daemon, "http_json", return_value=response):
            text, calls, thinking, blocks = daemon.openai_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(text, "Final answer")
        self.assertEqual(calls, [])
        self.assertEqual(blocks, {
            "reasoning_content": "Checked the file.",
            "reasoning_details": [{"text": "Considered options."}],
        })
        self.assertIn("Checked the file.", thinking)
        self.assertIn("Considered options.", thinking)
        self.assertEqual(thinking.count("Checked the file."), 1)

        response = {"choices": [{"message": {
            "content": None,
            "reasoning_content": "Need the file first.",
            "tool_calls": [{
                "id": "call_1",
                "type": "function",
                "function": {"name": "read_file",
                             "arguments": "{\"path\": \"/tmp/a\"}"},
            }],
        }}]}
        with mock.patch.object(daemon, "http_json", return_value=response):
            _text, calls, thinking, blocks = daemon.openai_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(thinking, "Need the file first.")
        self.assertEqual(blocks, {"reasoning_content": "Need the file first."})
        messages = []
        daemon.append_assistant("openai", messages, "", calls, blocks)
        self.assertEqual(messages[0]["reasoning_content"], "Need the file first.")
        self.assertNotIn("reasoning_details", messages[0])
        self.assertEqual(messages[0]["tool_calls"][0]["id"], "call_1")

        response = {"choices": [{"message": {
            "content": "<think>Plan first</think>\nVisible answer"
        }}]}
        with mock.patch.object(daemon, "http_json", return_value=response):
            text, _calls, thinking, _blocks = daemon.openai_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(text, "Visible answer")
        self.assertEqual(thinking, "Plan first")

        response = {"choices": [{"message": {
            "content": "Visible", "reasoning_details": [{"text": "Detail A"}]
        }}]}
        with mock.patch.object(daemon, "http_json", return_value=response):
            _text, _calls, thinking, _blocks = daemon.openai_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(thinking, "Detail A")

    def test_openai_content_parts_extract_reasoning(self):
        response = {"choices": [{"message": {"content": [
            {"type": "reasoning", "text": "Think part"},
            {"type": "text", "text": "Visible part"},
        ]}}]}
        with mock.patch.object(daemon, "http_json", return_value=response):
            text, _calls, thinking, _blocks = daemon.openai_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(text, "Visible part")
        self.assertEqual(thinking, "Think part")

    def test_anthropic_thinking_blocks_are_reported_and_preserved(self):
        response = {"content": [
            {"type": "thinking", "thinking": "Let me inspect the file.",
             "signature": "sig-123"},
            {"type": "text", "text": "I will read it."},
            {"type": "tool_use", "id": "call_1", "name": "read_file",
             "input": {"path": "/tmp/a"}},
        ]}
        with mock.patch.object(daemon, "http_json", return_value=response):
            text, calls, thinking, blocks = daemon.anthropic_agent_turn(
                {"baseUrl": "https://example.test/v1", "model": "m"},
                [], "", {},
            )
        self.assertEqual(text, "I will read it.")
        self.assertEqual(calls[0]["name"], "read_file")
        self.assertEqual(thinking, "Let me inspect the file.")
        self.assertEqual(blocks[0]["signature"], "sig-123")

        messages = []
        daemon.append_assistant("anthropic", messages, text, calls, blocks)
        assistant_blocks = messages[0]["content"]
        self.assertEqual(assistant_blocks[0]["type"], "thinking")
        self.assertEqual(assistant_blocks[0]["signature"], "sig-123")
        self.assertEqual(assistant_blocks[2]["type"], "tool_use")

    def test_thinking_stream_events_reassemble(self):
        events = []
        original_send = daemon.send
        original_sleep = daemon.time.sleep
        daemon.send = lambda obj: events.append(obj) or True
        daemon.time.sleep = lambda _seconds: None
        try:
            self.assertTrue(daemon.send_thinking_stream("r1", "step one\nstep two"))
        finally:
            daemon.send = original_send
            daemon.time.sleep = original_sleep
        self.assertTrue(events)
        self.assertTrue(all(e["type"] == "thinking" and e["id"] == "r1" for e in events))
        self.assertEqual("".join(e["text"] for e in events), "step one\nstep two")


class InputToolTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.original_ydotool = daemon._ydotool
        self.original_sleep = daemon.time.sleep
        self.original_cursor = daemon._cursor_position

        def fake_ydotool(args, timeout=10, input_text=None):
            self.calls.append((list(args), input_text))
            return True, ""

        daemon._ydotool = fake_ydotool
        daemon.time.sleep = lambda _seconds: None

    def tearDown(self):
        daemon._ydotool = self.original_ydotool
        daemon.time.sleep = self.original_sleep
        daemon._cursor_position = self.original_cursor

    def test_keyboard_key_combo_and_actions(self):
        ok, output = daemon.tool_keyboard_key({"keys": "ctrl+shift+t"})
        self.assertTrue(ok)
        self.assertIn("ctrl+shift+t", output)
        args, input_text = self.calls[-1]
        self.assertEqual(args, [
            "key", "-d", "18",
            "29:1", "42:1", "20:1", "20:0", "42:0", "29:0",
        ])
        self.assertIsNone(input_text)

        ok, _ = daemon.tool_keyboard_key({"keys": "A"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0],
                         ["key", "-d", "18", "42:1", "30:1", "30:0", "42:0"])

        ok, _ = daemon.tool_keyboard_key({"keys": "shift+a"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0],
                         ["key", "-d", "18", "42:1", "30:1", "30:0", "42:0"])

        ok, _ = daemon.tool_keyboard_key({"keys": "?"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0],
                         ["key", "-d", "18", "42:1", "53:1", "53:0", "42:0"])

        ok, _ = daemon.tool_keyboard_key({"keys": "ctrl+plus"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0],
                         ["key", "-d", "18", "29:1", "42:1", "13:1", "13:0", "42:0", "29:0"])

        ok, _ = daemon.tool_keyboard_key({"keys": "enter", "action": "down"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0], ["key", "-d", "18", "28:1"])

        ok, _ = daemon.tool_keyboard_key({"keys": "ctrl+c", "action": "up"})
        self.assertTrue(ok)
        self.assertEqual(self.calls[-1][0], ["key", "-d", "18", "46:0", "29:0"])

        ok, output = daemon.tool_keyboard_key({"keys": "tab", "repeat": 2})
        self.assertTrue(ok)
        self.assertIn("×2", output)
        self.assertEqual(self.calls[-1][0].count("15:1"), 2)

        before = len(self.calls)
        ok, output = daemon.tool_keyboard_key({"keys": "not-a-key"})
        self.assertFalse(ok)
        self.assertIn("unknown key name", output)
        self.assertEqual(len(self.calls), before)

    def test_keyboard_type_uses_stdin_file_mode(self):
        ok, output = daemon.tool_keyboard_type({"text": "hello - world"})
        self.assertTrue(ok)
        self.assertEqual(output, "Typed 13 characters.")
        args, input_text = self.calls[-1]
        self.assertEqual(args, ["type", "-d", "6", "-H", "6", "-f", "-"])
        self.assertEqual(input_text, "hello - world")
        ok, _ = daemon.tool_keyboard_type({"text": ""})
        self.assertFalse(ok)

    def test_mouse_drag_press_move_release(self):
        daemon._cursor_position = lambda: (10, 20)
        ok, output = daemon.tool_mouse_drag({
            "to_x": 30, "to_y": 40, "duration": 0.1,
        })
        self.assertTrue(ok)
        self.assertIn("10,20", output)
        args = [c[0] for c in self.calls]
        self.assertEqual(args[0], ["click", "0x40"])
        self.assertEqual(args[-1], ["click", "0x80"])
        moves = [a for a in args if a[:2] == ["mousemove", "--absolute"]]
        self.assertEqual(len(moves), 2)
        self.assertIn("30", moves[-1])
        self.assertIn("40", moves[-1])

    def test_mouse_click_uses_expected_button_codes(self):
        ok, _ = daemon.tool_mouse_click({"button": "right", "count": 2, "x": 5, "y": 6})
        self.assertTrue(ok)
        self.assertEqual(self.calls[0][0],
                         ["mousemove", "--absolute", "-x", "5", "-y", "6"])
        self.assertEqual(self.calls[1][0], ["click", "-r", "2", "-D", "60", "0xC1"])


class AgentLoopPolicyTests(unittest.TestCase):
    def setUp(self):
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
        with daemon._held_keys_lock:
            daemon._held_keys.clear()
        daemon.send = lambda obj: self.events.append(obj) or True
        daemon.time.sleep = lambda _seconds: None

    def tearDown(self):
        for name, value in self.original.items():
            setattr(daemon, name, value)
        daemon.clear_cancelled("policy-test")
        with daemon._held_keys_lock:
            daemon._held_keys.clear()

    def _provider_responses(self, tool_name, args):
        tool_response = {"choices": [{"message": {
            "content": "",
            "tool_calls": [{
                "id": "call_1",
                "type": "function",
                "function": {"name": tool_name, "arguments": json.dumps(args)},
            }],
        }}]}
        final_response = {"choices": [{"message": {"content": "All done."}}]}
        responses = [tool_response, final_response]
        daemon.http_json = lambda *a, **k: responses.pop(0)

    def _request(self, features=None, approvals=None):
        return {
            "type": "agent",
            "id": "policy-test",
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

    def test_mouse_click_runs_without_approval_by_default(self):
        self._provider_responses("mouse_click", {"x": 1, "y": 2})
        daemon.run_tool = self._run_tool_fake

        def forbidden(*_a, **_k):
            raise AssertionError("input should not ask for approval by default")

        daemon.await_approval = forbidden
        daemon.handle_agent(self._request())
        self.assertEqual(self.runs, [("mouse_click", {"x": 1, "y": 2})])
        self.assertEqual(self._events("approval"), [])
        tools = self._events("tool")
        self.assertTrue(tools[0]["pending"])
        self.assertTrue(tools[-1]["ok"])
        self.assertEqual(self._events("done")[-1]["text"], "All done.")

    def test_input_approval_switch_denies_when_user_declines(self):
        self._provider_responses("keyboard_type", {"text": "hi"})

        def decline(request_id, call_id, name, args):
            self.approvals.append((call_id, name))
            return False

        daemon.await_approval = decline
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request(approvals={"input": True}))
        self.assertEqual(self.approvals, [("call_1", "keyboard_type")])
        self.assertEqual(self.runs, [])
        denied = [e for e in self._events("tool") if e.get("denied")]
        self.assertEqual(len(denied), 1)
        self.assertFalse(denied[0]["ok"])

    def test_command_approval_defaults_on_and_can_be_turned_off(self):
        self._provider_responses("run_command", {"command": "echo hi"})

        def decline(request_id, call_id, name, args):
            self.approvals.append((call_id, name))
            return False

        daemon.await_approval = decline
        daemon.run_tool = self._run_tool_fake
        daemon.handle_agent(self._request())
        self.assertEqual(self.approvals, [("call_1", "run_command")])
        self.assertEqual(self.runs, [])

        self.events.clear()
        self.approvals.clear()
        self._provider_responses("run_command", {"command": "echo hi"})
        daemon.handle_agent(self._request(approvals={"commands": False}))
        self.assertEqual(self.approvals, [])
        self.assertEqual(self.runs[0][0], "run_command")

    def test_update_plan_streams_event_and_tool_result_without_approval(self):
        steps = [
            {"title": "Inspect files", "status": "completed"},
            {"title": "Implement change", "status": "in_progress"},
            {"title": "Run tests", "status": "pending"},
        ]
        responses = [
            {"choices": [{"message": {
                "content": "",
                "tool_calls": [{
                    "id": "call_plan",
                    "type": "function",
                    "function": {
                        "name": "update_plan",
                        "arguments": json.dumps({"steps": steps}),
                    },
                }],
            }}]},
            {"choices": [{"message": {"content": "Working on it."}}]},
        ]
        payloads = []

        def fake_http(_url, _headers, payload):
            payloads.append(payload)
            return responses.pop(0)

        daemon.http_json = fake_http

        def forbidden(*_a, **_k):
            raise AssertionError("update_plan must not ask for approval")

        daemon.await_approval = forbidden
        daemon.handle_agent(self._request())
        plans = self._events("plan")
        self.assertEqual(len(plans), 1)
        self.assertEqual(plans[0]["id"], "policy-test")
        self.assertEqual(plans[0]["callId"], "call_plan")
        self.assertEqual(plans[0]["steps"], steps)
        self.assertEqual(self._events("tool"), [])
        self.assertEqual(self._events("done")[-1]["text"], "Working on it.")
        tool_messages = [
            m for m in payloads[1]["messages"] if m.get("role") == "tool"
        ]
        self.assertEqual(len(tool_messages), 1)
        self.assertIn("Task list updated (1/3 completed)", tool_messages[0]["content"])

    def test_invalid_plan_is_returned_to_model_without_plan_event(self):
        bad = {"steps": [
            {"title": "One", "status": "in_progress"},
            {"title": "Two", "status": "in_progress"},
        ]}
        responses = [
            {"choices": [{"message": {
                "content": "",
                "tool_calls": [{
                    "id": "call_plan",
                    "type": "function",
                    "function": {
                        "name": "update_plan",
                        "arguments": json.dumps(bad),
                    },
                }],
            }}]},
            {"choices": [{"message": {"content": "I will fix the list."}}]},
        ]
        payloads = []

        def fake_http(_url, _headers, payload):
            payloads.append(payload)
            return responses.pop(0)

        daemon.http_json = fake_http
        daemon.handle_agent(self._request())
        self.assertEqual(self._events("plan"), [])
        tool_messages = [
            m for m in payloads[1]["messages"] if m.get("role") == "tool"
        ]
        self.assertEqual(len(tool_messages), 1)
        self.assertIn("only one step", tool_messages[0]["content"])

    def test_held_keys_are_released_when_provider_fails(self):
        first = {"choices": [{"message": {
            "content": "",
            "tool_calls": [{
                "id": "call_down",
                "type": "function",
                "function": {
                    "name": "keyboard_key",
                    "arguments": json.dumps({
                        "keys": "ctrl+shift+t", "action": "down",
                    }),
                },
            }],
        }}]}
        calls = []

        def fake_http(*_a, **_k):
            if not calls:
                calls.append("http")
                return first
            raise RuntimeError("provider failed")

        daemon.http_json = fake_http
        ydotool_calls = []

        def fake_ydotool(args, timeout=10, input_text=None):
            ydotool_calls.append(list(args))
            return True, ""

        original_ydotool = daemon._ydotool
        daemon._ydotool = fake_ydotool
        try:
            daemon.handle_agent(self._request())
        finally:
            daemon._ydotool = original_ydotool
        self.assertEqual(ydotool_calls[0],
                         ["key", "-d", "18", "29:1", "42:1", "20:1"])
        self.assertEqual(ydotool_calls[-1],
                         ["key", "-d", "18", "20:0", "42:0", "29:0"])
        self.assertIn("provider failed", self._events("error")[-1]["message"])
        self.assertEqual(daemon._held_keys, {})

    def test_held_keys_are_released_immediately_when_stopped(self):
        first = {"choices": [{"message": {
            "content": "",
            "tool_calls": [{
                "id": "call_down",
                "type": "function",
                "function": {
                    "name": "keyboard_key",
                    "arguments": json.dumps({"keys": "enter", "action": "down"}),
                },
            }],
        }}]}
        responses = [first]

        def fake_http(*_a, **_k):
            if responses:
                return responses.pop(0)
            daemon.mark_cancelled("policy-test")
            return {"choices": [{"message": {"content": "ignored"}}]}

        daemon.http_json = fake_http
        ydotool_calls = []

        def fake_ydotool(args, timeout=10, input_text=None):
            ydotool_calls.append(list(args))
            return True, ""

        original_ydotool = daemon._ydotool
        daemon._ydotool = fake_ydotool
        try:
            daemon.handle_agent(self._request())
        finally:
            daemon._ydotool = original_ydotool
        self.assertEqual(ydotool_calls, [
            ["key", "-d", "18", "28:1"],
            ["key", "-d", "18", "28:0"],
        ])
        self.assertEqual(self._events("done"), [])
        self.assertEqual(daemon._held_keys, {})

    def test_disabled_input_feature_refuses_even_without_approval(self):
        self._provider_responses("keyboard_key", {"keys": "enter"})
        daemon.run_tool = self._run_tool_fake
        daemon.await_approval = self._run_tool_fake  # should never be reached
        daemon.handle_agent(self._request(features={"mouse": False}))
        self.assertEqual(self.runs, [])
        tool = self._events("tool")[-1]
        self.assertFalse(tool["ok"])
        self.assertIn("turned off", tool["output"])


if __name__ == "__main__":
    unittest.main()
