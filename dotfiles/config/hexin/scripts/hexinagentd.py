#!/usr/bin/env python3
"""HexinAgent daemon.

Bridges two FIFOs to the Quickshell window:

  /tmp/hexinagent_ipc.fifo        daemon -> UI   (one JSON object per line)
  /tmp/hexinagent_user_input.fifo UI -> daemon  (one JSON object per line)

Requests
  {"type": "chat", "id", "provider", "kind", "baseUrl", "apiKey", "model",
   "temperature", "systemPrompt", "messages": [{"role", "content"}]}
  {"type": "agent", ...same fields...}    tool-calling loop (the UI path)
  {"type": "approve", "callId", "approved"}
  {"type": "input-result", "callId", "value", "cancelled"}
  {"type": "run",  "id", "command"}
  {"type": "stop", "id"}
  {"type": "ping"}

Responses
  {"type": "ready"}
  {"type": "done", "id", "text"}
  {"type": "error", "id", "message"}
  {"type": "approval", "id", "callId", "name", "args"}
  {"type": "input", "id", "callId", "name", "args", "prompt", "secret"}
  {"type": "tool", "id", "callId", "name", "args", "pending"?}
  {"type": "tool", "id", "callId", "name", "args", "output", "ok", "denied"?}
  {"type": "plan", "id", "callId", "steps": [{"title", "status"}]}
  {"type": "metrics", "id", "aiInferenceMs", "aiSteps", "toolMs",
   "screenshotMs", "fastact": {...}, "totalTaskMs"}    timings for the request
  {"type": "run-result", "id", "command", "title", "output", "exitCode", "error"}
  {"type": "proposal", "title", "message", "code"}      (legacy path)

The agent loop calls the provider with native tools. Read-only tools run at
once; the actions listed in APPROVAL_CATEGORIES send an `approval` event and
block until the UI answers with `approve` (or the request is stopped) when the
matching switch in the request's `approvals` map is on. Commands, file changes
and project creation ask by default; keyboard and mouse input defaults to
running without approval. Mouse moves and wheel scrolling always run
immediately, using ydotool and the logical monitor layout that the screenshot
tool reports.
Coding projects live under ~/Projects/HexinAgent; run_command takes an optional
`cwd` (a project name or absolute path) so builds and tests run there.

`update_plan` creates or replaces the visible step-by-step task list for the
current request and streams it to the UI as a `plan` event. It is a UI/progress
tool (no files or commands): the full list is sent each time, statuses are
`pending`, `in_progress` or `completed`, and at most one step may be in progress
at once so the agent works through complex tasks one step at a time.

Settings > HexinAgent policy arrives in each `agent` request as `enabled`,
`features` and `approvals`. Disabled tools are removed from the model's tool
list and refused if the model asks anyway; package commands are refused when
package management is off. The approvals map controls which action classes
pause for an approval card (commands, files, projects, input).

User messages may carry `attachments` (image paths picked in the composer).
The daemon validates and encodes them as provider-native multimodal content
(base64 image blocks for Anthropic, image_url data URLs for OpenAI-compatible
endpoints). Reasoning fields returned by providers are streamed to the UI as
`thinking` events.

Commands run on a pseudo-terminal, so sudo and other interactive programs can
prompt. When a command waits for input the daemon sends an `input` event and
blocks until the UI answers with `input-result`. Input values never enter the
captured output, the chat history, or the model's context: echo is disabled on
the pty and every value is scrubbed from the output before it is sent.

The UI feeds a run-result back to the model as a "[tool result]" user turn so the
assistant can explain the output in plain language or propose the next action.

Anything that is not JSON is treated as the old plain-text protocol, so an
older UI build keeps working.

The input FIFO is read with blocking I/O: the reader waits in open() until a
writer connects and then waits in read() for its bytes, so an idle daemon uses
no CPU. The UI writes each request with a short-lived `printf > fifo` writer,
which closes the pipe right after the write, so every message is followed by
EOF; the reader closes and reopens then, after a short sleep, and keeps
running. API work happens on threads, so the reader never blocks on HTTP.
"""

import base64
import fcntl
import fnmatch
import hashlib
import html as html_module
import json
import os
import pty
import re
import select
import shlex
import shutil
import signal
import socket
import struct
import subprocess
import sys
import termios
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

IPC_IN = "/tmp/hexinagent_ipc.fifo"
IPC_OUT = "/tmp/hexinagent_user_input.fifo"

REVIEW_COMMANDS = {"sudo", "pacman", "yay", "paru", "systemctl", "rm", "mkfs", "dd", "mount", "umount"}

_send_lock = threading.Lock()
_cancelled = set()
_cancel_lock = threading.Lock()
# Keys currently held down by keyboard_key(action="down") per request. They are
# released when the matching up arrives or when the request ends, so a stop or
# provider failure can never leave Ctrl/Shift/Alt stuck across the desktop.
_held_keys = {}
_held_keys_lock = threading.Lock()

MAX_OUTPUT = 4000
MAX_TOOL_OUTPUT = 12000
MAX_READ_BYTES = 200000
# Planned multi-step tasks need room for several tool turns per step.
MAX_AGENT_STEPS = 48
APPROVAL_TIMEOUT = 600
INPUT_TIMEOUT = 600
# How long the pty has to stay quiet before its tail is treated as a prompt.
PROMPT_QUIET = 0.45
# Live terminal output: how often a running command pushes a snapshot to the
# UI, and how much of it to send (the card tails the last lines).
STREAM_INTERVAL = 0.15
STREAM_MAX_CHARS = 12000
MAX_IMAGE_DIM = 1600
MAX_IMAGE_BYTES = 8 * 1024 * 1024


def screenshot_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(base, "hexin", "hexinagent", "screenshots")


# Coding projects the agent creates live here. Relative `cwd` values passed to
# run_command resolve against this root, so `cwd: "my-app"` means
# ~/Projects/HexinAgent/my-app.
PROJECT_ROOT = os.path.expanduser("~/Projects/HexinAgent")
_PROJECT_NAME_RX = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def project_path(name):
    """Return the absolute directory for a project name, validating the name."""
    raw = (name or "").strip()
    if not raw:
        raise ValueError("a project name is required")
    if raw in (".", "..") or raw.startswith(".") or "/" in raw or "\\" in raw:
        raise ValueError(
            "invalid project name `%s`: use letters, digits, dots, dashes and "
            "underscores" % raw
        )
    if not _PROJECT_NAME_RX.fullmatch(raw):
        raise ValueError(
            "invalid project name `%s`: use letters, digits, dots, dashes and "
            "underscores (max 64 characters)" % raw
        )
    return os.path.join(PROJECT_ROOT, raw)


def resolve_cwd(cwd):
    """Resolve run_command's optional working directory.

    Relative paths (including a bare project name) are relative to
    ~/Projects/HexinAgent. Absolute paths are accepted so the agent can work in
    an existing repository too. The directory must already exist.
    """
    raw = (cwd or "").strip()
    if not raw:
        return None
    path = os.path.expanduser(raw)
    relative = not os.path.isabs(path)
    if relative:
        path = os.path.join(PROJECT_ROOT, path)
    path = os.path.realpath(path)
    root = os.path.realpath(PROJECT_ROOT)
    if relative and os.path.commonpath([path, root]) != root:
        raise ValueError(
            "relative cwd must stay inside %s; use an absolute path for anything "
            "else" % PROJECT_ROOT
        )
    if not os.path.isdir(path):
        raise ValueError("working directory does not exist: %s" % path)
    return path

# Tools that change the machine. The category maps a tool to one switch in the
# UI's `approvals` map; a category whose switch is on asks the UI and waits for
# the user before the tool runs. Read-only tools are not listed and always run.
APPROVAL_CATEGORIES = {
    "run_command": "commands",
    "write_file": "files",
    "edit_file": "files",
    "create_project": "projects",
    "mouse_click": "input",
    "mouse_drag": "input",
    "keyboard_type": "input",
    "keyboard_key": "input",
    "run_actions": "input",
}
# Kept as a derived set for older callers/tests. The defaults below are what an
# old UI build (which does not send `approvals`) gets. Input control is allowed
# without an approval card by default; everything else that changes the
# machine still asks first.
APPROVAL_TOOLS = set(APPROVAL_CATEGORIES)
DEFAULT_APPROVALS = {
    "commands": True,
    "files": True,
    "projects": True,
    "input": False,
}


def approval_required(name, approvals):
    category = APPROVAL_CATEGORIES.get(name)
    if not category:
        return False
    if not isinstance(approvals, dict):
        approvals = {}
    value = approvals.get(category, DEFAULT_APPROVALS.get(category, True))
    return value is not False

_approvals = {}
_approval_lock = threading.Lock()

# Interactive prompts (sudo passwords, "continue? [y/N]", ...). Keyed by call id
# so the UI can answer the exact command that is waiting.
_inputs = {}
_input_lock = threading.Lock()

# The tool call currently running on this thread. exec_command() reads it to
# know which request/call id an input prompt belongs to.
_tool_ctx = threading.local()


# ───────────────────────────── plumbing ─────────────────────────────


def ensure_fifos():
    import stat

    for path in (IPC_IN, IPC_OUT):
        try:
            if stat.S_ISFIFO(os.stat(path).st_mode):
                continue
            os.unlink(path)
        except FileNotFoundError:
            pass
        except OSError:
            pass
        try:
            os.mkfifo(path, 0o600)
        except FileExistsError:
            pass
        except OSError:
            pass


def send(obj):
    """Push one JSON line to the UI. Never blocks."""
    if not isinstance(obj, dict):
        obj = {"type": "done", "text": str(obj)}
    payload = (json.dumps(obj, ensure_ascii=False) + "\n").encode()
    with _send_lock:
        try:
            fd = os.open(IPC_IN, os.O_WRONLY | os.O_NONBLOCK)
        except OSError:
            return False
        try:
            # os.write() may take only part of the payload on a pipe; keep
            # pushing the remainder while the reader drains it.
            view = memoryview(payload)
            while view:
                try:
                    written = os.write(fd, view)
                except BlockingIOError:
                    # Pipe buffer is full: wait for the reader to drain it.
                    if not select.select([], [fd], [], 1.0)[1]:
                        return False
                    continue
                if written <= 0:
                    return False
                view = view[written:]
            return True
        except OSError:
            return False
        finally:
            os.close(fd)


def is_cancelled(request_id):
    with _cancel_lock:
        return request_id in _cancelled


def mark_cancelled(request_id):
    with _cancel_lock:
        _cancelled.add(request_id)
    # Release immediately so a stop while a provider call is still in flight
    # does not leave a held key active for the whole HTTP timeout.
    release_held_keys(request_id)


def clear_cancelled(request_id):
    with _cancel_lock:
        _cancelled.discard(request_id)


# ───────────────────────────── HTTP ─────────────────────────────

# Rate limits and short outages are worth a quiet retry; anything longer than
# this would block the request past the UI's watchdog, so fail with advice.
MAX_HTTP_RETRIES = 2
RETRY_MAX_WAIT = 20.0


def _json_object(body):
    try:
        parsed = json.loads(body)
    except Exception:
        return {}
    return parsed if isinstance(parsed, dict) else {}


def _error_text(body, parsed):
    err = parsed.get("error") if isinstance(parsed, dict) else None
    if isinstance(err, dict):
        return str(err.get("message") or "")
    if isinstance(err, str):
        return err
    return ""


def _retry_delay(headers, parsed):
    """Seconds the provider asked us to wait, or None."""
    value = ""
    try:
        value = headers.get("Retry-After") or headers.get("retry-after") or ""
    except Exception:  # noqa: BLE001
        value = ""
    value = str(value).strip()
    if value:
        try:
            return max(0.0, float(value))
        except ValueError:
            pass
    # Google puts the wait in error.details[].retryDelay ("31s").
    err = parsed.get("error") if isinstance(parsed, dict) else None
    if isinstance(err, dict):
        for detail in err.get("details") or []:
            if not isinstance(detail, dict):
                continue
            delay = detail.get("retryDelay")
            if isinstance(delay, str) and delay.endswith("s"):
                try:
                    return max(0.0, float(delay[:-1]))
                except ValueError:
                    continue
    return None


def _http_error_message(code, body, parsed, wait=None):
    text = _error_text(body, parsed).strip()
    extra = ("\n\n" + text[:300]) if text else ""
    if code == 429:
        if wait is None:
            wait = _retry_delay(None, parsed)
        if wait:
            return (
                "Rate limit reached (HTTP 429). Retry in about %ds, or switch "
                "model/provider in Settings.%s"
                % (max(1, int(round(wait))), extra)
            )
        return (
            "Rate limit reached (HTTP 429). Wait a moment and try again, or "
            "switch model/provider in Settings.%s" % extra
        )
    if code == 503:
        return (
            "The provider is temporarily unavailable (HTTP 503). Try again in "
            "a moment, or switch model/provider in Settings.%s" % extra
        )
    return "HTTP %s: %s" % (code, (text or body.strip())[:600] or str(code))


def http_json(url, headers, payload, timeout=150):
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers=headers,
        method="POST",
    )
    attempt = 0
    while True:
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8", "replace"))
        except urllib.error.HTTPError as exc:
            body = ""
            try:
                body = exc.read().decode("utf-8", "replace")
            except Exception:  # noqa: BLE001
                pass
            parsed = _json_object(body)
            wait = _retry_delay(exc.headers, parsed)
            if exc.code in (429, 503) and attempt < MAX_HTTP_RETRIES:
                delay = wait if wait is not None else (2.0 * (2 ** attempt))
                if delay <= RETRY_MAX_WAIT:
                    attempt += 1
                    time.sleep(delay)
                    continue
            raise RuntimeError(_http_error_message(exc.code, body, parsed, wait))
        except urllib.error.URLError as exc:
            raise RuntimeError("Cannot reach %s — %s" % (url, exc.reason))
        except TimeoutError:
            raise RuntimeError("The provider timed out.")


def openai_url(base):
    base = (base or "https://api.openai.com/v1").rstrip("/")
    if base.endswith("/chat/completions"):
        return base
    return base + "/chat/completions"


def anthropic_url(base):
    base = (base or "https://api.anthropic.com/v1").rstrip("/")
    if base.endswith("/messages"):
        return base
    return base + "/messages"


def openai_chat(req):
    base = req.get("baseUrl") or ""
    model = req.get("model") or ""
    key = req.get("apiKey") or ""
    messages = []
    system = req.get("systemPrompt") or ""
    if system:
        messages.append({"role": "system", "content": system})
    messages.extend(req.get("messages") or [])

    payload = {"model": model, "messages": messages}
    temp = req.get("temperature")
    # The o-series rejects temperature and system messages in some versions;
    # leaving it out is the compatible choice for those ids.
    if temp is not None and not model.startswith(("o1", "o3", "o4")):
        payload["temperature"] = max(0.0, min(2.0, float(temp)))

    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
        "User-Agent": "hexinagent/1.0",
    }
    if key:
        headers["Authorization"] = "Bearer " + key
    # OpenRouter likes these but they are harmless elsewhere.
    headers["HTTP-Referer"] = "https://github.com/hexin"
    headers["X-Title"] = "HexinAgent"

    data = http_json(openai_url(base), headers, payload)
    choices = data.get("choices") or []
    if not choices:
        raise RuntimeError("The provider returned no choices.")
    content = (choices[0].get("message") or {}).get("content")
    content, _thinking = _read_content(content)
    if not content:
        content = choices[0].get("text") or ""
    if not content:
        raise RuntimeError("The provider returned an empty message.")
    return content


def anthropic_chat(req):
    base = req.get("baseUrl") or ""
    model = req.get("model") or ""
    key = req.get("apiKey") or ""
    messages = [m for m in (req.get("messages") or []) if m.get("role") in ("user", "assistant")]
    payload = {
        "model": model,
        "max_tokens": 4096,
        "messages": messages,
    }
    system = req.get("systemPrompt") or ""
    if system:
        payload["system"] = system
    temp = req.get("temperature")
    if temp is not None:
        payload["temperature"] = max(0.0, min(1.0, float(temp)))

    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
        "anthropic-version": "2023-06-01",
        "User-Agent": "hexinagent/1.0",
    }
    if key:
        headers["x-api-key"] = key

    data = http_json(anthropic_url(base), headers, payload)
    blocks = data.get("content") or []
    text, _thinking = _read_content(blocks)
    if not text:
        raise RuntimeError("The provider returned an empty message.")
    return text


def handle_chat(req):
    request_id = req.get("id") or ""
    try:
        kind = "anthropic" if req.get("kind") == "anthropic" else "openai"
        req = dict(req)
        req["messages"] = prepare_messages(kind, req.get("messages") or [])
        if kind == "anthropic":
            text = anthropic_chat(req)
        else:
            text = openai_chat(req)
        if is_cancelled(request_id):
            return
        send({"type": "done", "id": request_id, "text": text})
    except Exception as exc:  # noqa: BLE001
        if is_cancelled(request_id):
            return
        send({"type": "error", "id": request_id, "message": str(exc)})
    finally:
        clear_cancelled(request_id)


# ───────────────────────────── commands ─────────────────────────────


def run_command(request_id, command):
    # The legacy `run` request has no tool call id; give it one so an
    # interactive prompt can be matched back to the card in the UI.
    _tool_ctx.request_id = request_id
    _tool_ctx.call_id = (request_id or "run") + ":run"
    result = exec_command(command, 300)
    send({
        "type": "run-result",
        "id": request_id,
        "command": command,
        "title": "Done" if result["ok"] else "Failed",
        "output": result["output"],
        "exitCode": result["exitCode"],
        "error": not result["ok"],
    })


def handle_run(req):
    command = (req.get("command") or "").strip()
    if not command:
        send({"type": "error", "id": req.get("id") or "", "message": "Empty command."})
        return
    run_command(req.get("id") or "", command)


# ───────────────────────────── tools ─────────────────────────────
#
# The agent calls these natively. Read-only tools run as soon as the model asks;
# tools in APPROVAL_CATEGORIES ask for an approval card when their category's
# switch is on in the request's approvals map.

TOOL_SPECS = [
    {
        "name": "read_file",
        "description": "Read a text file from disk. Returns the file's contents. Use start_line/end_line for large files instead of reading everything.",
        "parameters": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Absolute path, or ~/relative to the home directory."},
                "start_line": {"type": "integer", "description": "First line to return (1-based). Optional."},
                "end_line": {"type": "integer", "description": "Last line to return (inclusive). Optional."},
            },
            "required": ["path"],
        },
    },
    {
        "name": "list_dir",
        "description": "List the entries of a directory. Directories end in /; files show their size.",
        "parameters": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "Directory to list. Defaults to the home directory."},
            },
            "required": [],
        },
    },
    {
        "name": "search_files",
        "description": "Search file contents under a directory with a regular expression. Skips .git, node_modules and cache directories.",
        "parameters": {
            "type": "object",
            "properties": {
                "pattern": {"type": "string", "description": "Regular expression to look for."},
                "path": {"type": "string", "description": "Directory to search. Defaults to the home directory."},
                "glob": {"type": "string", "description": "Only search files matching this glob, e.g. *.qml or *.lua."},
            },
            "required": ["pattern"],
        },
    },
    {
        "name": "fetch_url",
        "description": "Fetch a web page or text file over HTTP(S) and return it as readable text (HTML is stripped to plain text).",
        "parameters": {
            "type": "object",
            "properties": {
                "url": {"type": "string", "description": "Full http:// or https:// URL."},
            },
            "required": ["url"],
        },
    },
    {
        "name": "web_search",
        "description": "Search the web and return result titles, URLs and snippets. Use this when you need current information you cannot get from local files.",
        "parameters": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Search query."},
            },
            "required": ["query"],
        },
    },
    {
        "name": "update_plan",
        "description": "Create or update the visible task list for the current request. For complex or multi-step work, split the job into a short ordered list of concrete steps first, then work through them one by one. Always send the complete list on every update, mark the step you are working on as `in_progress`, and mark it `completed` as soon as it is done before moving to the next. At most one step may be `in_progress` at a time. Skip this tool for simple one-step requests.",
        "parameters": {
            "type": "object",
            "properties": {
                "steps": {
                    "type": "array",
                    "description": "The complete ordered task list, including already completed steps.",
                    "items": {
                        "type": "object",
                        "properties": {
                            "title": {"type": "string", "description": "Short, concrete task description."},
                            "status": {"type": "string", "enum": ["pending", "in_progress", "completed"], "description": "Task state: pending, in_progress or completed."},
                        },
                        "required": ["title", "status"],
                    },
                },
            },
            "required": ["steps"],
        },
    },
    {
        "name": "screenshot",
        "description": "Capture the screen and return it as an image you can see. Read-only and runs immediately. Captures the whole desktop by default; use `region` or `monitor` to narrow it. Use this when the user asks what is on screen, before clicking, dragging or typing with the keyboard/mouse tools, or when a visual check helps. The result includes the monitor layout in logical coordinates for the mouse tools.",
        "parameters": {
            "type": "object",
            "properties": {
                "region": {"type": "string", "description": "Optional grim geometry, e.g. `100,100 800x600`."},
                "monitor": {"type": "string", "description": "Optional output name, e.g. eDP-1."},
                "cursor": {"type": "boolean", "description": "Include the mouse cursor. Defaults to false."},
            },
            "required": [],
        },
    },
    {
        "name": "mouse_move",
        "description": "Move the mouse pointer to absolute desktop coordinates. Runs immediately, without an approval card. Coordinates are in the compositor's logical layout: the screenshot tool reports each monitor's origin, size and scale, so use those numbers to turn what you see into x/y. If the next step is a click, prefer passing x/y to mouse_click instead of moving first.",
        "parameters": {
            "type": "object",
            "properties": {
                "x": {"type": "integer", "description": "Absolute X coordinate in the desktop layout."},
                "y": {"type": "integer", "description": "Absolute Y coordinate in the desktop layout."},
            },
            "required": ["x", "y"],
        },
    },
    {
        "name": "mouse_click",
        "description": "Click a mouse button, optionally moving the pointer to x,y first. Take a screenshot first so you know exactly what is under the pointer, and explain what you are about to click. Mouse input runs without approval by default; if the user turns on input approval in Settings > HexinAgent the call waits for an approval card.",
        "parameters": {
            "type": "object",
            "properties": {
                "x": {"type": "integer", "description": "Optional absolute X coordinate to move to before clicking."},
                "y": {"type": "integer", "description": "Optional absolute Y coordinate to move to before clicking."},
                "button": {"type": "string", "enum": ["left", "right", "middle"], "description": "Mouse button. Defaults to left."},
                "count": {"type": "integer", "description": "Number of clicks, 1-5. Defaults to 1."},
            },
            "required": [],
        },
    },
    {
        "name": "mouse_scroll",
        "description": "Scroll the mouse wheel at the current pointer position. Runs immediately, without an approval card. Use it to read more of a page or list after a screenshot.",
        "parameters": {
            "type": "object",
            "properties": {
                "direction": {"type": "string", "enum": ["up", "down", "left", "right"], "description": "Wheel direction. Defaults to down."},
                "amount": {"type": "integer", "description": "Number of wheel steps, 1-50. Defaults to 3."},
            },
            "required": [],
        },
    },
    {
        "name": "mouse_drag",
        "description": "Press a mouse button at a start position, drag to a target position and release. Use it to select text, move sliders, drag windows or select items. Take a screenshot first and explain what you are dragging. Runs without approval by default; waits for approval only if input approval is enabled in Settings > HexinAgent.",
        "parameters": {
            "type": "object",
            "properties": {
                "from_x": {"type": "integer", "description": "Optional absolute start X. Omit from_x and from_y to drag from the current pointer position."},
                "from_y": {"type": "integer", "description": "Optional absolute start Y."},
                "to_x": {"type": "integer", "description": "Absolute target X coordinate."},
                "to_y": {"type": "integer", "description": "Absolute target Y coordinate."},
                "button": {"type": "string", "enum": ["left", "right", "middle"], "description": "Mouse button to hold. Defaults to left."},
                "duration": {"type": "number", "description": "Seconds to spread the drag over, 0.05-3. Defaults to 0.35."},
            },
            "required": ["to_x", "to_y"],
        },
    },
    {
        "name": "keyboard_type",
        "description": "Type literal text into the currently focused window. Use this for filling text fields, search boxes and editors; use keyboard_key for shortcuts and special keys. Focus the right window first (click it or ask the user). Runs without approval by default; waits for approval only if input approval is enabled in Settings > HexinAgent.",
        "parameters": {
            "type": "object",
            "properties": {
                "text": {"type": "string", "description": "Exact text to type (newlines and spaces are sent as typed)."},
            },
            "required": ["text"],
        },
    },
    {
        "name": "keyboard_key",
        "description": "Press a key or key combination such as `enter`, `escape`, `tab`, `ctrl+c`, `ctrl+shift+t`, `alt+tab` or `super+shift+s`. Take a screenshot first if the target window might not be focused, and explain what you will press. Use action `down` / `up` to hold keys across another action (for example hold ctrl, click, then release ctrl). Runs without approval by default; waits for approval only if input approval is enabled in Settings > HexinAgent.",
        "parameters": {
            "type": "object",
            "properties": {
                "keys": {"type": "string", "description": "Key name or `+`-joined combination, e.g. `enter`, `ctrl+c`, `super+shift+s`."},
                "action": {"type": "string", "enum": ["tap", "down", "up"], "description": "tap presses and releases the keys (default); down holds them; up releases them."},
                "repeat": {"type": "integer", "description": "For action tap, repeat the key press 1-20 times. Defaults to 1."},
            },
            "required": ["keys"],
        },
    },
    {
        "name": "run_actions",
        "description": "Run a batch of desktop input actions locally in one step, without an AI round-trip between actions. Use this instead of many separate mouse_*/keyboard_* calls for multi-step interactions (for example click a field, type text, press enter). Take one screenshot first to read coordinates. Actions: move (x,y), click (x?,y?,button,count), scroll (direction,amount), drag (to_x,to_y,from_x?,from_y?,button,duration), type (text), key (keys,mode tap/down/up,repeat), wait (seconds), screenshot (region?,monitor?,expect changed/same). Screenshots are only captured at screenshot actions; the first screenshot is a baseline, and `expect` verifies a later one against it and stops the batch on an unexpected state. Mark sensitive actions (passwords, irreversible clicks) with `sensitive`: true so they always require approval. Runs without approval by default unless input approval is on; waits for approval before executing the whole batch. Returns per-action results and timings, and attaches the last screenshot.",
        "parameters": {
            "type": "object",
            "properties": {
                "actions": {
                    "type": "array",
                    "description": "Ordered list of actions to execute locally. 1-50 actions.",
                    "items": {
                        "type": "object",
                        "properties": {
                            "action": {"type": "string", "enum": ["move", "click", "scroll", "drag", "type", "key", "wait", "screenshot"]},
                            "x": {"type": "integer", "description": "Absolute X for move/click."},
                            "y": {"type": "integer", "description": "Absolute Y for move/click."},
                            "from_x": {"type": "integer", "description": "Absolute drag start X (optional)."},
                            "from_y": {"type": "integer", "description": "Absolute drag start Y (optional)."},
                            "to_x": {"type": "integer", "description": "Absolute drag target X."},
                            "to_y": {"type": "integer", "description": "Absolute drag target Y."},
                            "button": {"type": "string", "enum": ["left", "right", "middle"]},
                            "count": {"type": "integer", "description": "Click count, 1-5. Defaults to 1."},
                            "direction": {"type": "string", "enum": ["up", "down", "left", "right"]},
                            "amount": {"type": "integer", "description": "Wheel steps, 1-50. Defaults to 3."},
                            "duration": {"type": "number", "description": "Drag duration in seconds, 0.05-3. Defaults to 0.35."},
                            "text": {"type": "string", "description": "Literal ASCII text to type."},
                            "keys": {"type": "string", "description": "Key or combination such as `enter`, `ctrl+c`, `ctrl+shift+t`."},
                            "mode": {"type": "string", "enum": ["tap", "down", "up"], "description": "For key: tap presses and releases (default), down holds, up releases."},
                            "repeat": {"type": "integer", "description": "Key repeat count, 1-20 (mode tap only)."},
                            "seconds": {"type": "number", "description": "For wait: 0-30 seconds."},
                            "region": {"type": "string", "description": "For screenshot: grim geometry like `100,100 800x600`."},
                            "monitor": {"type": "string", "description": "For screenshot: output name like eDP-1."},
                            "expect": {"type": "string", "enum": ["changed", "same"], "description": "For screenshot verification against the previous capture in this batch."},
                            "sensitive": {"type": "boolean", "description": "Mark password entry or other sensitive operations to always require approval."},
                        },
                        "required": ["action"],
                    },
                },
                "timeout": {"type": "number", "description": "Seconds before the whole batch is stopped. Defaults to 15."},
            },
            "required": ["actions"],
        },
    },
    {
        "name": "create_project",
        "description": "Create a coding project directory under ~/Projects/HexinAgent/<name> and return its path. All coding projects you make must live there. Call this first, then add files with write_file and build/test with run_command using that path as `cwd`. Whether this waits for an approval card depends on Settings > HexinAgent (it asks by default).",
        "parameters": {
            "type": "object",
            "properties": {
                "name": {"type": "string", "description": "Project folder name, e.g. `tic-tac-toe`. Letters, digits, dots, dashes and underscores only; no slashes."},
            },
            "required": ["name"],
        },
    },
    {
        "name": "write_file",
        "description": "Create or overwrite a file with the given content. Parent directories are created. Whether this waits for an approval card depends on Settings > HexinAgent (it asks by default).",
        "parameters": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "File to write."},
                "content": {"type": "string", "description": "Full new contents of the file."},
            },
            "required": ["path", "content"],
        },
    },
    {
        "name": "edit_file",
        "description": "Replace one exact string in an existing file. old_string must occur exactly once. Whether this waits for an approval card depends on Settings > HexinAgent (it asks by default).",
        "parameters": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "File to edit."},
                "old_string": {"type": "string", "description": "Exact text to replace, including indentation."},
                "new_string": {"type": "string", "description": "Replacement text."},
            },
            "required": ["path", "old_string", "new_string"],
        },
    },
    {
        "name": "run_command",
        "description": "Run a shell command and return its combined stdout/stderr and exit code. Whether this waits for an approval card depends on Settings > HexinAgent (it asks by default). Control the shell with the grouped `hexin` CLI (`hexin shell`, `hexin panel`, `hexin desktop`, `hexin config`, `hexin agent`, `hexin system`); run `hexin --help` for usage. Hyprland actions use the Lua dispatchers, e.g. `hyprctl dispatch 'hl.dsp.focus({workspace = 3})'`; legacy words like `workspace 3` fail on Hyprland 0.57. To install packages, prefer the official repos: `sudo pacman -S --needed <pkg>`. Only if the package is not in the repos and is available on the AUR, use `yay -S --needed <pkg>`. For coding projects, pass `cwd` (a project name like `my-app` resolves under ~/Projects/HexinAgent) and run the project's real build/test command there.",
        "parameters": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "Shell command to run."},
                "cwd": {"type": "string", "description": "Working directory. A relative value (e.g. `my-app`) is resolved under ~/Projects/HexinAgent; an absolute path is used as-is. Defaults to the daemon's directory."},
                "timeout": {"type": "integer", "description": "Seconds before giving up. Defaults to 300."},
            },
            "required": ["command"],
        },
    },
]


# Which Settings > HexinAgent switch owns each tool. A missing feature key
# means "always available" (the read-only tools). The UI sends this map with
# every agent request; the daemon removes disabled tools from the model's tool
# list *and* refuses them if the model asks anyway.
FEATURE_TOOLS = {
    "create_project": "projects",
    "run_command": "commands",
    "write_file": "files",
    "edit_file": "files",
    "fetch_url": "web",
    "web_search": "web",
    "screenshot": "screenshots",
    "mouse_move": "mouse",
    "mouse_click": "mouse",
    "mouse_scroll": "mouse",
    "mouse_drag": "mouse",
    "keyboard_type": "mouse",
    "keyboard_key": "mouse",
    "run_actions": "mouse",
}

FEATURE_LABELS = {
    "projects": "coding projects",
    "commands": "running shell commands",
    "files": "writing or editing files",
    "packages": "package management",
    "web": "web access",
    "screenshots": "screen capture",
    "mouse": "keyboard and mouse control",
}


def tool_enabled(name, features):
    feature = FEATURE_TOOLS.get(name)
    if not feature:
        return True
    return (features or {}).get(feature, True) is not False


def enabled_tools(features):
    return [t for t in TOOL_SPECS if tool_enabled(t["name"], features)]


def openai_tools(features=None):
    return [
        {
            "type": "function",
            "function": {
                "name": t["name"],
                "description": t["description"],
                "parameters": t["parameters"],
            },
        }
        for t in enabled_tools(features)
    ]


def anthropic_tools(features=None):
    return [
        {
            "name": t["name"],
            "description": t["description"],
            "input_schema": t["parameters"],
        }
        for t in enabled_tools(features)
    ]


_PACKAGE_MANAGERS = {
    "pacman", "yay", "paru", "pikaur", "trizen", "pamac",
    "flatpak", "snap", "apt", "apt-get", "dnf", "zypper", "nix-env",
}
_PACKAGE_WRAPPERS = {"sudo", "doas", "env", "nohup", "time", "command", "exec", "xargs"}
_SHELLS = {"sh", "bash", "zsh", "dash", "fish", "ksh"}
_PACKAGE_SPLIT_RX = re.compile(r"(?:\|\||&&|[;|\n])")


def _skip_wrappers(words):
    """Index of the real command after env assignments, sudo, env, …"""
    i = 0
    while i < len(words):
        word = words[i]
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", word):
            i += 1
            continue
        base = os.path.basename(word)
        if base not in _PACKAGE_WRAPPERS:
            break
        i += 1
        while i < len(words) and words[i].startswith("-"):
            flag = words[i]
            if flag == "--":
                i += 1
                break
            i += 1
            # These flags consume the next word (sudo -u user ...).
            if flag in ("-u", "-g", "-p", "-C", "-h", "-r", "-t", "-U"):
                i += 1
    return i


def _iter_commands(command, _depth=0):
    """Yield (executable, args) for each command in a shell string.

    Env assignments and wrappers (`sudo`, `doas`, `env`, `nohup`, `xargs`, …)
    are stripped, and `sh -c '…'` is followed into the inner command. Yields
    nothing for a segment with no command.
    """
    if _depth > 4:
        return
    for part in _PACKAGE_SPLIT_RX.split(command or ""):
        try:
            words = shlex.split(part, comments=False, posix=True)
        except ValueError:
            words = part.split()
        i = _skip_wrappers(words)
        if i >= len(words):
            continue
        base = os.path.basename(words[i])
        if base in _SHELLS:
            # bash -lc 'pacman -S …' — the flag is a cluster like -lc or -ec.
            for j in range(i + 1, len(words)):
                flag = words[j]
                if flag.startswith("-") and not flag.startswith("--") and "c" in flag[1:]:
                    yield from _iter_commands(" ".join(words[j + 1:]), _depth + 1)
                    break
            continue
        yield base, words[i + 1:]


def package_manager_in(command):
    """Return a package manager used by a shell command, or "".

    `grep pacman file` is not a package operation; a real invocation is.
    """
    for base, _args in _iter_commands(command):
        if base in _PACKAGE_MANAGERS:
            return base
    return ""


# pacman-style operations that only read state. `-Si`, `-Ss`, `-Qu`, `-Ql`, …
_PACMAN_QUERY_MODS = set("isglp")


def _pacman_changes(args):
    """True for a pacman/yay/paru invocation that installs, removes or upgrades."""
    for arg in args:
        if arg == "--":
            break
        if arg.startswith("--"):
            if arg in ("--sync", "--remove", "--upgrade", "--database"):
                return True
            continue
        if not arg.startswith("-") or len(arg) < 2:
            continue
        op = arg[1]
        if op in ("R", "U"):
            return True
        if op == "S":
            mods = arg[2:]
            # `-S` installs; `-Sy`/`-Su`/`-Sc`/`-Sw` change state. Modifiers
            # like `-Si`, `-Ss`, `-Sg`, `-Sl` and `-Sp` only query.
            if not mods or any(ch not in _PACMAN_QUERY_MODS for ch in mods):
                return True
    return False


_PACKAGE_ACTIONS = {
    "flatpak": {"install", "uninstall", "update", "remove", "upgrade", "repair"},
    "snap": {"install", "remove", "refresh", "revert"},
    "apt": {"install", "remove", "purge", "upgrade", "dist-upgrade", "autoremove"},
    "apt-get": {"install", "remove", "purge", "upgrade", "dist-upgrade", "autoremove"},
    "dnf": {"install", "remove", "upgrade", "erase", "update", "downgrade"},
    "zypper": {"install", "remove", "update", "dup", "in", "rm", "patch"},
    "pamac": {"install", "remove", "update", "build", "reinstall", "upgrade"},
    "nix-env": {"-i", "--install", "-e", "--uninstall", "--upgrade"},
}


def package_change_in(command):
    """Return the package manager if the command would change packages.

    Read-only queries (`pacman -Qu`, `pacman -Si`, `flatpak list`, `apt list`)
    are allowed while package management is off; installs, removals and
    upgrades are not.
    """
    for base, args in _iter_commands(command):
        if base not in _PACKAGE_MANAGERS:
            continue
        if base in ("pacman", "yay", "paru", "pikaur", "trizen"):
            if _pacman_changes(args):
                return base
        elif any(arg in _PACKAGE_ACTIONS.get(base, ()) for arg in args):
            return base
    return ""


def _resolve(path, default="~"):
    raw = (path or default or "").strip()
    if not raw:
        raise ValueError("a path is required")
    return os.path.expanduser(raw)


def _clip(text):
    if len(text) > MAX_TOOL_OUTPUT:
        return text[:MAX_TOOL_OUTPUT] + "\n… (truncated)"
    return text


def exec_command(command, timeout=300, cwd=None):
    """Run a shell command on a pty and return {ok, output, exitCode}.

    A pty (rather than a plain pipe) lets sudo, ssh, pacman and friends show
    their prompts. Prompt text is forwarded to the UI, the answer is written
    back to the terminal, and the answer itself is scrubbed from the output so
    it can never reach the model or the chat history.
    """
    request_id = getattr(_tool_ctx, "request_id", "") or ""
    call_id = getattr(_tool_ctx, "call_id", "") or (
        "cmd" + str(int(time.time() * 1000))
    )
    return _run_pty(command, timeout, request_id, call_id, cwd)


_ANSI_RX = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]"
    r"|\x1b\][^\x07]*(?:\x07|\x1b\\)"
    r"|\x1b[@-_]"
)

# A prompt is only considered after the terminal has been quiet for a moment,
# so ordinary output that happens to end with a colon is not mistaken for one.
_PASSWORD_RX = re.compile(
    r"(?i)(?:^|\n)\s*(?:\[sudo\]\s*)?(?:enter\s+(?:the\s+)?)?"
    r"(?:password|passphrase|passcode|pin|verification\s+code)"
    r"(?:\s+for\s+[^:\n]+)?\s*[:?]\s*$"
)
_SECRET_RX = re.compile(
    r"(?i)(?:^|\n)\s*[^\n]{0,160}\b(?:"
    r"secret|token|api[\s_-]?key|access[\s_-]?key|private[\s_-]?key|"
    r"auth(?:entication)?\s+code|otp|2fa|verification\s+code|"
    r"recovery\s+code|credential|passphrase|password|passcode|pin"
    r")\b[^\n]{0,120}[:?]\s*$"
)
_CONFIRM_RX = re.compile(
    r"(?i)(?:^|\n)[^\n]{0,200}(?:"
    r"\[(?:y/n|yes/no)\]|\((?:yes/no|y/n)\)|"
    r"are you sure|do you want to continue|continue\?|proceed\?|overwrite\?"
    r")\s*[:?]?\s*$"
)
_GENERIC_RX = re.compile(
    r"(?i)(?:^|\n)\s*[^\n]{0,200}\b(?:"
    r"enter|input|type|choose|select|provide|specify|answer|confirm|continue|"
    r"proceed|name|username|user|email|url|code|number|amount|path|value|"
    r"token|key|password|passphrase|pin"
    r")\b[^\n]{0,120}[:?]\s*$"
)
_PRESS_RX = re.compile(
    r"(?i)(?:^|\n)[^\n]{0,160}(?:press\s+any\s+key|hit\s+any\s+key)[^\n]{0,40}$"
)
# A generic prompt is just a short line that ends like one. It is only trusted
# when the process is actually blocked reading the terminal.
_PROMPT_END_RX = re.compile(
    r"(?i)(?:^|\n)\s*[^\n]{0,200}(?:[:?]|[\]\)])\s*$"
)

_TTY_WAIT_CHANNELS = {
    "wait_woken",
    "n_tty_read",
    "tty_read",
    "do_select",
    "core_sys_select",
    "poll_schedule_timeout",
    "do_poll",
    "ep_poll",
    "do_epoll_wait",
}


def _strip_ansi(text):
    return _ANSI_RX.sub("", text)


def _echo_off(master):
    """True when the terminal is not echoing input (sudo, read -s, ...)."""
    try:
        attrs = termios.tcgetattr(master)
    except Exception:  # noqa: BLE001
        return False
    return not (attrs[3] & termios.ECHO)


def _tty_waiting(master, pid):
    """True when a process in the pty's foreground group is blocked on it.

    This is what separates a real prompt from ordinary output that happens to
    end with a colon while the command is busy doing something else.
    """
    try:
        pgrp = os.tcgetpgrp(master)
    except OSError:
        pgrp = pid
    try:
        entries = os.listdir("/proc")
    except OSError:
        return False
    for entry in entries:
        if not entry.isdigit():
            continue
        base = "/proc/" + entry
        try:
            with open(base + "/stat", "r") as f:
                stat = f.read()
            # The comm field can contain spaces and brackets, so split after
            # the last ')' instead of on whitespace.
            close = stat.rfind(")")
            if close < 0:
                continue
            rest = stat[close + 2:].split()
            if len(rest) < 3 or int(rest[2]) != pgrp:
                continue
            with open(base + "/wchan", "r") as f:
                wchan = f.read().strip()
            if not any(ch in wchan for ch in _TTY_WAIT_CHANNELS):
                continue
            fd_dir = base + "/fd"
            for fd in os.listdir(fd_dir):
                try:
                    target = os.readlink(os.path.join(fd_dir, fd))
                except OSError:
                    continue
                if target.startswith("/dev/pts/") or target == "/dev/tty":
                    return True
        except OSError:
            continue
    return False


def _scrub_private(text, private):
    """Remove every answer the user typed from the captured output.

    Long and secret values are removed wherever they appear; short answers
    (``y``, ``no``) are only removed when they are a whole line, so ordinary
    output is not mangled.
    """
    for value, secret in private:
        if not value:
            continue
        if secret or len(value) >= 3:
            text = text.replace(value, "[hidden]")
        else:
            text = re.sub(
                r"(?m)^" + re.escape(value) + r"[ \t]*$", "[hidden]", text
            )
    return text


def detect_prompt(text):
    """Return (prompt, secret, strong) when the tail is waiting for input.

    `strong` prompts are recognised by their wording and can be shown at once.
    Weak prompts (any short line ending in :, ? or a bracket) are only used
    after confirming the process is blocked on the terminal.
    """
    tail = _strip_ansi(text)[-800:]
    if not tail.strip():
        return None
    line = tail.rstrip("\r\n").split("\n")[-1].strip()
    if not line:
        return None
    if _PASSWORD_RX.search(tail) or _SECRET_RX.search(tail):
        return line, True, True
    if _CONFIRM_RX.search(tail):
        return line, False, True
    if _PRESS_RX.search(tail):
        return line, False, True
    if _GENERIC_RX.search(tail):
        return line, False, True
    if _PROMPT_END_RX.search(tail):
        return line, False, False
    return None


def _poll_child(pid):
    """Reap a child if it has exited: (done, exit_code)."""
    try:
        got, status = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        return True, None
    except OSError:
        return True, None
    if got == 0:
        return False, None
    try:
        return True, os.waitstatus_to_exitcode(status)
    except Exception:  # noqa: BLE001
        return True, None


def _wait_child(pid, timeout):
    deadline = time.time() + max(0.0, timeout)
    while time.time() < deadline:
        done, code = _poll_child(pid)
        if done:
            return True, code
        time.sleep(0.05)
    return False, None


def _kill_child(pid):
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(pid, sig)
        except OSError:
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        if _wait_child(pid, 1.0)[0]:
            return


def _run_pty(command, timeout, request_id, call_id, cwd=None):
    timeout = max(1, int(timeout or 300))

    env = os.environ.copy()
    env.setdefault("TERM", "xterm-256color")
    # Keep pagers from swallowing the command behind an interactive view.
    for name in ("PAGER", "GIT_PAGER", "SYSTEMD_PAGER", "MANPAGER"):
        env[name] = "cat"
    env["LESS"] = "FRX"
    # A stale askpass helper would bypass the prompt we want to show.
    env.pop("SUDO_ASKPASS", None)

    try:
        pid, master = pty.fork()
    except OSError as exc:
        return {"ok": False, "output": "Failed to start: %s" % exc, "exitCode": None}

    if pid == 0:
        # Child: pty.fork() has already made the slave our stdin/stdout/stderr
        # and our controlling terminal, so sudo can prompt normally.
        try:
            if cwd:
                os.chdir(cwd)
            os.execvpe("/bin/sh", ["sh", "-c", command], env)
        except Exception:  # noqa: BLE001
            os._exit(127)

    # Do not echo typed answers back into the captured stream.
    # (The terminal's echo flag is checked per prompt below: sudo and read -s
    # turn it off themselves, which is how we know to mask the input.)

    text = ""
    private = []
    deadline = time.time() + timeout
    scan_from = 0
    last_data = time.time()
    timed_out = False
    cancelled = False
    done = False
    exit_code = None
    tty_waiting = False
    tty_checked_at = 0.0
    last_stream = 0.0
    stream_len = 0

    def stream(force=False):
        """Push the output so far to the UI while the command is still running."""
        nonlocal last_stream, stream_len
        if not force and len(text) == stream_len:
            return
        now = time.time()
        if not force and now - last_stream < STREAM_INTERVAL:
            return
        last_stream = now
        stream_len = len(text)
        # Only the tail can reach the card, so do not re-render megabytes.
        tail = text[-(STREAM_MAX_CHARS * 2):]
        body = _strip_ansi(tail).replace("\r\n", "\n").replace("\r", "\n")
        body = _scrub_private(body, private)
        if len(body) > STREAM_MAX_CHARS:
            body = "…\n" + body[-STREAM_MAX_CHARS:]
        send({
            "type": "tool-output",
            "id": request_id,
            "callId": call_id,
            "output": body,
        })

    try:
        while True:
            if is_cancelled(request_id):
                cancelled = True
                _kill_child(pid)
                done, exit_code = _poll_child(pid)
                break

            now = time.time()
            if now > deadline:
                timed_out = True
                _kill_child(pid)
                done, exit_code = _poll_child(pid)
                break

            try:
                ready, _, _ = select.select([master], [], [], 0.1)
            except (InterruptedError, OSError):
                ready = []

            if ready:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    chunk = b""
                if chunk:
                    text += chunk.decode("utf-8", "replace")
                    last_data = time.time()
                    stream()
                    continue
                # EOF on the slave: the command closed the terminal.
                done, exit_code = _poll_child(pid)
                if not done:
                    done, exit_code = _wait_child(pid, 1.0)
                break

            done, exit_code = _poll_child(pid)
            if done:
                # Drain whatever is still buffered before the pty goes away.
                while True:
                    try:
                        ready, _, _ = select.select([master], [], [], 0)
                    except (InterruptedError, OSError):
                        break
                    if not ready:
                        break
                    try:
                        more = os.read(master, 4096)
                    except OSError:
                        break
                    if not more:
                        break
                    text += more.decode("utf-8", "replace")
                break

            quiet = time.time() - last_data
            if quiet < PROMPT_QUIET:
                continue

            # Flush the tail of the output before deciding whether the command
            # is waiting for input, so the user sees the prompt in context.
            stream()

            found = detect_prompt(text[scan_from:])
            if found and found[2]:
                prompt, secret, _ = found
            else:
                # Weak or missing prompt text: only trust it once the process
                # is genuinely blocked on the terminal. The check is cached so
                # an idle wait does not scan /proc ten times a second.
                if time.time() - tty_checked_at >= 0.5:
                    tty_waiting = _tty_waiting(master, pid)
                    tty_checked_at = time.time()
                if not tty_waiting:
                    continue
                if found:
                    prompt, secret, _ = found
                else:
                    prompt, secret = "The command is waiting for input.", False

            # sudo, read -s and anything else that turned echo off is asking
            # for something private even if its prompt text is not obvious.
            if _echo_off(master):
                secret = True

            stream(force=True)
            value, user_cancelled = await_input(
                request_id, call_id, prompt, secret, command
            )
            waited = time.time() - now
            if user_cancelled:
                cancelled = True
                try:
                    os.write(master, b"\x03")
                except OSError:
                    pass
                _kill_child(pid)
                done, exit_code = _poll_child(pid)
                break

            if value:
                private.append((value, secret))
            try:
                os.write(master, (value + "\n").encode("utf-8", "replace"))
            except OSError:
                pass
            scan_from = len(text)
            last_data = time.time()
            # Time spent waiting for the user does not count against the
            # command's own timeout.
            deadline += waited

        if not done:
            _kill_child(pid)
            done, exit_code = _poll_child(pid)
    finally:
        try:
            os.close(master)
        except OSError:
            pass

    body = _strip_ansi(text).replace("\r\n", "\n").replace("\r", "\n")
    body = _scrub_private(body, private).strip()
    if timed_out:
        note = "Timed out after %ss." % timeout
        body = note + ("\n" + body if body else "")
    elif cancelled:
        note = "Cancelled by the user."
        body = note + ("\n" + body if body else "")
    if len(body) > MAX_OUTPUT:
        body = body[:MAX_OUTPUT] + "\n…"
    ok = not timed_out and not cancelled and exit_code == 0
    return {
        "ok": ok,
        "output": body or "(no output)",
        "exitCode": exit_code,
    }


def tool_read_file(args):
    path = _resolve(args.get("path"))
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        data = f.read(MAX_READ_BYTES + 1)
    truncated = len(data) > MAX_READ_BYTES
    if truncated:
        data = data[:MAX_READ_BYTES]
    lines = data.splitlines()
    try:
        start = max(1, int(args.get("start_line") or 1))
        end = int(args.get("end_line") or len(lines))
    except (TypeError, ValueError):
        start, end = 1, len(lines)
    end = min(max(start, end), len(lines))
    body = "\n".join(lines[start - 1:end])
    note = ""
    if truncated:
        note = "\n… (file truncated at %d bytes)" % MAX_READ_BYTES
    if not body:
        body = "(empty file)"
    return True, _clip("File: %s (lines %d-%d of %d)\n%s%s" % (path, start, end, len(lines), body, note))


def tool_list_dir(args):
    path = _resolve(args.get("path"))
    rows = []
    with os.scandir(path) as it:
        entries = sorted(it, key=lambda e: (not e.is_dir(), e.name.lower()))
        for entry in entries[:400]:
            try:
                if entry.is_dir():
                    rows.append("d  %s/" % entry.name)
                else:
                    rows.append("-  %s  (%d B)" % (entry.name, entry.stat().st_size))
            except OSError:
                rows.append("?  %s" % entry.name)
    if not rows:
        return True, "%s is empty." % path
    more = "" if len(rows) < 400 else "\n… (more entries not shown)"
    return True, _clip("Directory: %s\n%s%s" % (path, "\n".join(rows), more))


SKIP_DIRS = {".git", "node_modules", "__pycache__", ".cache", ".local/share/Trash", ".npm", ".cargo/registry"}


def tool_search_files(args):
    pattern = args.get("pattern") or ""
    if not pattern:
        return False, "pattern is required"
    root = _resolve(args.get("path"), "~")
    glob = args.get("glob") or "*"
    try:
        rx = re.compile(pattern)
    except re.error as exc:
        return False, "Invalid regular expression: %s" % exc

    hits = []
    scanned = 0
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS and not d.startswith(".git")]
        for name in filenames:
            if not fnmatch.fnmatch(name, glob):
                continue
            full = os.path.join(dirpath, name)
            try:
                if os.path.getsize(full) > 2_000_000:
                    continue
                with open(full, "r", encoding="utf-8", errors="ignore") as f:
                    for lineno, line in enumerate(f, 1):
                        scanned += 1
                        if rx.search(line):
                            hits.append("%s:%d: %s" % (full, lineno, line.rstrip()[:240]))
                            if len(hits) >= 200:
                                break
            except (OSError, UnicodeError):
                continue
            if len(hits) >= 200:
                break
        if len(hits) >= 200:
            break

    if not hits:
        return True, "No matches for %r under %s (glob %s)." % (pattern, root, glob)
    return True, _clip("Matches for %r under %s:\n%s" % (pattern, root, "\n".join(hits)))


def _http_get(url, timeout=30):
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
            "Accept": "text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read(4_000_000), resp.headers.get("Content-Type", "")


def html_to_text(markup):
    text = re.sub(r"(?is)<(script|style|noscript|svg|template)[^>]*>.*?</\1>", " ", markup)
    text = re.sub(r"(?is)<!--.*?-->", " ", text)
    text = re.sub(r"(?i)<br\s*/?>", "\n", text)
    text = re.sub(r"(?i)</(p|div|li|tr|h[1-6]|section|article|header|footer|blockquote|pre)>", "\n", text)
    text = re.sub(r"(?s)<[^>]+>", " ", text)
    text = html_module.unescape(text)
    out = []
    blanks = 0
    for line in text.splitlines():
        line = re.sub(r"[ \t]+", " ", line).strip()
        if not line:
            blanks += 1
            if blanks > 1:
                continue
        else:
            blanks = 0
        out.append(line)
    return "\n".join(out).strip()


def tool_fetch_url(args):
    url = (args.get("url") or "").strip()
    if not url:
        return False, "url is required"
    if not re.match(r"^https?://", url):
        return False, "Only http:// and https:// URLs are supported."
    raw, ctype = _http_get(url, timeout=30)
    charset = "utf-8"
    m = re.search(r"charset=([\w-]+)", ctype or "", re.I)
    if m:
        charset = m.group(1)
    try:
        text = raw.decode(charset, "replace")
    except LookupError:
        text = raw.decode("utf-8", "replace")
    if "html" in (ctype or "").lower() or re.search(r"(?i)<(html|body|div|p)\b", text[:2000]):
        text = html_to_text(text)
    return True, _clip("Fetched %s\n\n%s" % (url, text or "(empty page)"))


# Search providers are tried in order. DuckDuckGo's HTML endpoint is clean
# when it answers, but it increasingly serves a bot challenge (202 + CAPTCHA)
# to desktop IPs; Seznam's web results need no key and fill in reliably.
def _web_search_duckduckgo(query):
    url = "https://html.duckduckgo.com/html/?q=" + urllib.parse.quote_plus(query)
    raw, _ = _http_get(url, timeout=25)
    page = raw.decode("utf-8", "replace")

    snippets = re.findall(r'class="result__snippet"[^>]*>(.*?)</a>', page, re.S)
    results = []
    for i, m in enumerate(re.finditer(r'<a\b([^>]*class="result__a"[^>]*)>(.*?)</a>', page, re.S)):
        attrs, inner = m.group(1), m.group(2)
        hm = re.search(r'href="([^"]+)"', attrs)
        if not hm:
            continue
        href = html_module.unescape(hm.group(1))
        if href.startswith("//"):
            href = "https:" + href
        parsed = urllib.parse.urlparse(href)
        qs = urllib.parse.parse_qs(parsed.query)
        if "uddg" in qs:
            href = qs["uddg"][0]
        if not re.match(r"^https?://", href):
            continue
        title = html_to_text(inner) or href
        snippet = ""
        if i < len(snippets):
            snippet = html_to_text(snippets[i])
        results.append((title, href, snippet))

    if results:
        return results, None
    if re.search(r"(?i)captcha|anomaly|bots use duckduckgo|challenge", page):
        return [], "blocked by a bot challenge"
    return [], "no results"


def _web_search_seznam(query):
    url = "https://search.seznam.cz/?q=" + urllib.parse.quote_plus(query)
    raw, _ = _http_get(url, timeout=25)
    page = raw.decode("utf-8", "replace")

    headings = list(
        re.finditer(r'<a\b([^>]*\bdata-e-a="heading"[^>]*)>(.*?)</a>', page, re.S)
    )
    results = []
    for i, m in enumerate(headings):
        hm = re.search(r'\bhref="([^"]*)"', m.group(1))
        if not hm:
            continue
        href = html_module.unescape(hm.group(1))
        if not re.match(r"^https?://", href):
            continue
        title = html_to_text(m.group(2)) or href
        end = headings[i + 1].start() if i + 1 < len(headings) else min(len(page), m.end() + 8000)
        segment = page[m.end():end]
        sm = re.search(
            r'<div[^>]*class="[^"]*\be69e8d\b[^"]*"[^>]*>(.*?)</div>', segment, re.S
        )
        snippet = html_to_text(sm.group(1)) if sm else ""
        results.append((title, href, snippet))

    if results:
        return results, None
    if re.search(r"(?i)captcha|ověřte|ověření|robot", page):
        return [], "blocked by a bot challenge"
    return [], "no results"


def _format_web_results(query, results):
    lines = []
    for i, (title, url, snippet) in enumerate(results[:8], 1):
        entry = "%d. %s\n   %s" % (i, title, url)
        if snippet:
            entry += "\n   " + snippet
        lines.append(entry)
    return _clip("Search: %s\n\n%s" % (query, "\n\n".join(lines)))


def tool_web_search(args):
    query = (args.get("query") or "").strip()
    if not query:
        return False, "query is required"
    failures = []
    connected = 0
    for name, search in (
        ("DuckDuckGo", _web_search_duckduckgo),
        ("Seznam", _web_search_seznam),
    ):
        try:
            results, problem = search(query)
        except Exception as exc:  # noqa: BLE001
            failures.append("%s: %s" % (name, exc))
            continue
        connected += 1
        if results:
            return True, _format_web_results(query, results)
        if problem:
            failures.append("%s: %s" % (name, problem))
    # If every provider raised a connection error, the search did not run at
    # all. Report that as a failure instead of a successful "No results".
    if failures and connected == 0:
        return False, "Web search failed for %r (%s)." % (
            query, "; ".join(failures)
        )
    if failures:
        return True, "No results for %r (%s)." % (query, "; ".join(failures))
    return True, "No results for %r." % query


def _png_size(path):
    try:
        with open(path, "rb") as f:
            head = f.read(24)
        if len(head) >= 24 and head[:8] == b"\x89PNG\r\n\x1a\n":
            return struct.unpack(">II", head[16:24])
    except OSError:
        pass
    return None


def _image_media(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in (".jpg", ".jpeg"):
        return "image/jpeg"
    if ext == ".webp":
        return "image/webp"
    if ext == ".gif":
        return "image/gif"
    if ext == ".bmp":
        return "image/bmp"
    return "image/png"


def upload_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(base, "hexin", "hexinagent", "uploads")


def _cleanup_uploads(folder):
    cutoff = time.time() - 7 * 24 * 3600
    try:
        with os.scandir(folder) as entries:
            for entry in entries:
                if not entry.name.startswith("img-") or not entry.is_file():
                    continue
                try:
                    if entry.stat().st_mtime < cutoff:
                        os.remove(entry.path)
                except OSError:
                    pass
    except OSError:
        pass


def _sniff_image(data):
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png", "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "jpg", "image/jpeg"
    if data.startswith((b"GIF87a", b"GIF89a")):
        return "gif", "image/gif"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp", "image/webp"
    if data.startswith(b"BM"):
        return "bmp", "image/bmp"
    return None, None


def image_from_path(raw):
    """Read and validate a user-attached image for a provider request.

    Returns the same {path, media, data, width, height} shape the screenshot
    tool uses. Rejects non-images and files over 32 MB; oversized or BMP
    images are converted/resized into the agent cache with ImageMagick when
    available so the provider receives a supported, bounded payload.
    """
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("image path is empty")
    path = os.path.realpath(os.path.expanduser(raw.strip()))
    if not os.path.isfile(path):
        raise ValueError("file does not exist")
    try:
        size = os.path.getsize(path)
    except OSError as exc:
        raise ValueError("cannot read image: %s" % exc)
    if size <= 0:
        raise ValueError("file is empty")
    if size > 32 * 1024 * 1024:
        raise ValueError("image is too large (max 32 MB)")
    try:
        with open(path, "rb") as f:
            data = f.read(33 * 1024 * 1024)
    except OSError as exc:
        raise ValueError("cannot read image: %s" % exc)

    ext, media = _sniff_image(data)
    if not ext:
        raise ValueError("only PNG, JPEG, GIF, WebP and BMP images can be attached")

    dims = _png_size(path) if ext == "png" else None
    needs_fix = ext == "bmp" or len(data) > MAX_IMAGE_BYTES
    if dims and max(dims) > MAX_IMAGE_DIM:
        needs_fix = True

    if needs_fix:
        folder = upload_dir()
        target_ext = "png" if ext == "bmp" else ext
        target = os.path.join(folder, "img-%d.%s" % (time.time_ns(), target_ext))
        try:
            os.makedirs(folder, mode=0o700, exist_ok=True)
            os.chmod(folder, 0o700)
        except OSError as exc:
            raise ValueError("cannot prepare image cache: %s" % exc)
        cmd = ["magick", path, "-resize", "%dx%d>" % (MAX_IMAGE_DIM, MAX_IMAGE_DIM),
               "-strip", target]
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        except FileNotFoundError:
            raise ValueError(
                "image is too large or unsupported (%s); install imagemagick "
                "or use a smaller PNG/JPEG/WebP" % ext.upper()
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise ValueError("could not convert image: %s" % exc)
        if proc.returncode != 0 or not os.path.isfile(target):
            detail = (proc.stderr or proc.stdout or "").strip()
            raise ValueError("could not convert image: %s" % (detail or "ImageMagick failed"))
        try:
            os.chmod(target, 0o600)
            with open(target, "rb") as f:
                fixed = f.read()
        except OSError as exc:
            raise ValueError("could not read converted image: %s" % exc)
        if len(fixed) > MAX_IMAGE_BYTES:
            raise ValueError("image is still too large after resizing (max 8 MB)")
        ext, media = _sniff_image(fixed)
        if not ext:
            raise ValueError("converted image is not a supported format")
        path, data = target, fixed
        dims = _png_size(path) if ext == "png" else None
        _cleanup_uploads(folder)

    return {
        "path": path,
        "media": media,
        "data": base64.b64encode(data).decode("ascii"),
        "width": dims[0] if dims else None,
        "height": dims[1] if dims else None,
    }


def prepare_messages(kind, messages):
    """Turn UI history (with local image paths) into provider wire messages."""
    wire = []
    for m in messages or []:
        if not isinstance(m, dict):
            continue
        role = m.get("role") or "user"
        if role not in ("system", "user", "assistant"):
            role = "user"
        if kind == "anthropic" and role == "system":
            continue
        content = m.get("content")
        if content is None:
            content = ""
        attachments = m.get("attachments")
        if role == "user" and isinstance(attachments, list) and attachments:
            if not isinstance(content, str):
                content, _extra_thinking = _read_content(content)
            images = []
            unavailable = []
            for raw in attachments:
                if not isinstance(raw, str) or not raw.strip():
                    continue
                try:
                    images.append(image_from_path(raw))
                except ValueError as exc:
                    # Old history keeps its attachment paths. If a file was
                    # moved or deleted later, skip that image instead of
                    # blocking every following turn in the conversation.
                    label = os.path.basename(raw.strip()) or "image"
                    unavailable.append("%s (%s)" % (label, exc))
            if unavailable:
                note = "[attachment unavailable: %s]" % "; ".join(unavailable)
                content = (content + "\n\n" + note).strip() if content else note
            if images:
                if kind == "anthropic":
                    blocks = []
                    if content:
                        blocks.append({"type": "text", "text": content})
                    for img in images:
                        blocks.append({
                            "type": "image",
                            "source": {
                                "type": "base64",
                                "media_type": img["media"],
                                "data": img["data"],
                            },
                        })
                    wire.append({"role": "user", "content": blocks})
                else:
                    blocks = []
                    if content:
                        blocks.append({"type": "text", "text": content})
                    for img in images:
                        blocks.append({
                            "type": "image_url",
                            "image_url": {
                                "url": "data:%s;base64,%s" % (img["media"], img["data"]),
                            },
                        })
                    wire.append({"role": "user", "content": blocks})
                continue
        wire.append({"role": role, "content": content})
    return wire


_THINK_TAG_RX = re.compile(r"<(think|thinking)>(.*?)</\1>", re.S | re.I)


def _reasoning_text(value):
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, list):
        parts = []
        for item in value:
            if isinstance(item, str):
                parts.append(item.strip())
            elif isinstance(item, dict):
                piece = (item.get("text") or item.get("thinking")
                         or item.get("reasoning_content") or item.get("reasoning"))
                if isinstance(piece, str):
                    parts.append(piece.strip())
        return "\n\n".join(p for p in parts if p)
    if isinstance(value, dict):
        return _reasoning_text(
            value.get("text") or value.get("thinking")
            or value.get("reasoning_content") or value.get("reasoning")
        )
    return ""


def _merge_thinking(*parts):
    out = []
    for part in parts:
        text = _reasoning_text(part)
        if text and text not in out:
            out.append(text)
    return "\n\n".join(out)


def _read_content(content):
    """Return (visible_text, thinking_from_content) for provider content."""
    if content is None:
        return "", ""
    if isinstance(content, str):
        thoughts = []

        def repl(match):
            body = (match.group(2) or "").strip()
            if body:
                thoughts.append(body)
            return ""

        cleaned = _THINK_TAG_RX.sub(repl, content)
        if thoughts:
            cleaned = cleaned.strip()
        return cleaned, "\n\n".join(thoughts)
    if isinstance(content, list):
        text_parts = []
        thoughts = []
        for part in content:
            if isinstance(part, str):
                text_parts.append(part)
                continue
            if not isinstance(part, dict):
                continue
            ptype = str(part.get("type") or "").lower()
            if ptype in ("reasoning", "thinking", "reasoning_content", "thought"):
                thought = _reasoning_text(part)
                if thought:
                    thoughts.append(thought)
                continue
            text = part.get("text")
            if isinstance(text, str):
                cleaned, thought = _read_content(text)
                if cleaned:
                    text_parts.append(cleaned)
                if thought:
                    thoughts.append(thought)
            thought = _reasoning_text(part.get("thinking"))
            if thought:
                thoughts.append(thought)
        return "".join(text_parts), "\n\n".join(thoughts)
    return str(content), ""


def _cleanup_screenshots(folder):
    cutoff = time.time() - 7 * 24 * 3600
    try:
        with os.scandir(folder) as entries:
            for entry in entries:
                if not entry.name.startswith("shot-") or not entry.is_file():
                    continue
                try:
                    if entry.stat().st_mtime < cutoff:
                        os.remove(entry.path)
                except OSError:
                    pass
    except OSError:
        pass


def tool_screenshot(args):
    """Capture the screen with grim and return the image for the model."""
    region = (args.get("region") or "").strip()
    monitor = (args.get("monitor") or "").strip()
    cursor = args.get("cursor") is True
    if region and not re.fullmatch(r"\d+,\d+ \d+x\d+", region):
        return False, "region must look like `100,100 800x600`"
    if monitor and not re.fullmatch(r"[A-Za-z0-9._:-]+", monitor):
        return False, "monitor contains invalid characters"

    folder = screenshot_dir()
    try:
        os.makedirs(folder, mode=0o700, exist_ok=True)
        os.chmod(folder, 0o700)
    except OSError as exc:
        return False, "Cannot create the screenshot folder: %s" % exc

    path = os.path.join(folder, "shot-%d.png" % time.time_ns())
    cmd = ["grim", "-t", "png"]
    if cursor:
        cmd.append("-c")
    if region:
        cmd.extend(["-g", region])
    if monitor:
        cmd.extend(["-o", monitor])
    cmd.append(path)
    capture_start = time.monotonic()
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    except FileNotFoundError:
        return False, "grim is not installed"
    except subprocess.TimeoutExpired:
        return False, "grim timed out"
    except OSError as exc:
        return False, "grim failed: %s" % exc
    if proc.returncode != 0 or not os.path.isfile(path):
        detail = (proc.stderr or proc.stdout or "").strip()
        return False, "grim failed: %s" % (detail or "no output")
    try:
        if hasattr(_tool_ctx, "screenshot_ms"):
            _tool_ctx.screenshot_ms = (getattr(_tool_ctx, "screenshot_ms", 0.0) or 0.0) + (
                (time.monotonic() - capture_start) * 1000.0
            )
    except Exception:  # noqa: BLE001
        pass

    try:
        os.chmod(path, 0o600)
    except OSError:
        pass

    # Keep the image small enough to send inline; grim can produce multi-MB
    # PNGs on HiDPI outputs.
    size = _png_size(path)
    if size and max(size) > MAX_IMAGE_DIM:
        try:
            subprocess.run(
                ["magick", path, "-resize", "%dx%d>" % (MAX_IMAGE_DIM, MAX_IMAGE_DIM),
                 "-strip", path],
                capture_output=True, text=True, timeout=30,
            )
        except (OSError, subprocess.TimeoutExpired):
            pass
        size = _png_size(path)

    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as exc:
        return False, "Cannot read the screenshot: %s" % exc
    if len(data) > MAX_IMAGE_BYTES:
        return False, "screenshot is too large (%d bytes); capture a smaller region" % len(data)

    _cleanup_screenshots(folder)
    dims = "%dx%d" % size if size else "unknown size"
    target = "region %s" % region if region else ("monitor %s" % monitor if monitor else "whole screen")
    image = {
        "path": path,
        "media": _image_media(path),
        "data": base64.b64encode(data).decode("ascii"),
        "width": size[0] if size else None,
        "height": size[1] if size else None,
    }
    message = "Screenshot captured (%s, %s): %s" % (target, dims, path)
    layout = _monitor_geometry()
    if layout:
        message += "\nMonitors (logical coordinates for the mouse tools): " + layout
    return True, message, image


def _monitor_geometry():
    """Describe the Hyprland monitor layout for mouse coordinates."""
    try:
        proc = subprocess.run(
            ["hyprctl", "-j", "monitors"],
            capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if proc.returncode != 0:
        return ""
    try:
        monitors = json.loads(proc.stdout or "[]")
    except ValueError:
        return ""
    parts = []
    for monitor in monitors:
        if not isinstance(monitor, dict):
            continue
        scale = monitor.get("scale", 1) or 1
        width = monitor.get("width", 0)
        height = monitor.get("height", 0)
        logical_w = int(round(width / scale))
        logical_h = int(round(height / scale))
        parts.append(
            "%s at %s,%s %sx%s scale %s (logical %sx%s)" % (
                monitor.get("name") or "?",
                monitor.get("x", 0),
                monitor.get("y", 0),
                width,
                height,
                scale,
                logical_w,
                logical_h,
            )
        )
    return "; ".join(parts)


# ───────────────────────────── mouse (ydotool) ─────────────────────────────
#
# ydotool talks to ydotoold over a socket and injects real input events, so the
# agent can drive anything on screen — not just this shell. Absolute moves use
# the compositor's logical layout, the same coordinates the screenshot tool
# reports. Moves and scrolling run immediately; clicks, drags and keyboard
# input are governed by the `input` approval switch (off by default).

MOUSE_BUTTONS = {
    "left": "0xC0",    # down + up
    "right": "0xC1",
    "middle": "0xC2",
}
MOUSE_BUTTON_NUMBERS = {"left": 0, "right": 1, "middle": 2}


def _button_code(button, mask):
    num = MOUSE_BUTTON_NUMBERS[button]
    if mask == "down":
        return "0x%02X" % (0x40 | num)
    if mask == "up":
        return "0x%02X" % (0x80 | num)
    return "0x%02X" % (0xC0 | num)


def _ydotool(args, timeout=10, input_text=None):
    try:
        proc = subprocess.run(
            ["ydotool"] + args,
            capture_output=True,
            text=True,
            input=input_text,
            timeout=timeout,
        )
    except FileNotFoundError:
        return False, "ydotool is not installed. Install it with `sudo pacman -S ydotool`."
    except subprocess.TimeoutExpired:
        return False, "ydotool timed out."
    except OSError as exc:
        return False, "ydotool failed: %s" % exc
    if proc.returncode == 0:
        return True, ""
    detail = (proc.stderr or proc.stdout or "").strip()
    low = detail.lower()
    if "socket" in low or "connect" in low or "ydotoold" in low:
        return False, "ydotoold is not running. Start it with `systemctl --user enable --now ydotool.service`."
    return False, "ydotool failed: %s" % (detail or "exit code %d" % proc.returncode)


def _mouse_coord(args, key):
    value = args.get(key)
    if isinstance(value, bool) or not isinstance(value, int):
        return None, "%s must be an integer" % key
    if value < 0 or value > 100000:
        return None, "%s is out of range" % key
    return value, ""


def _move_pointer(x, y):
    return _ydotool(["mousemove", "--absolute", "-x", str(x), "-y", str(y)])


def _cursor_position():
    """Read the pointer position from Hyprland, if available."""
    try:
        proc = subprocess.run(
            ["hyprctl", "cursorpos"], capture_output=True, text=True, timeout=5
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    match = re.match(r"\s*(-?\d+)\s*,\s*(-?\d+)", proc.stdout or "")
    if not match:
        return None
    x, y = int(match.group(1)), int(match.group(2))
    if x < 0 or y < 0:
        return None
    return x, y


def tool_mouse_move(args):
    x, err = _mouse_coord(args, "x")
    if err:
        return False, err
    y, err = _mouse_coord(args, "y")
    if err:
        return False, err
    ok, err = _move_pointer(x, y)
    if not ok:
        return False, err
    return True, "Moved the pointer to %d,%d." % (x, y)


def tool_mouse_click(args):
    button = str(args.get("button") or "left").strip().lower()
    if button not in MOUSE_BUTTONS:
        return False, "button must be left, right or middle"
    count = args.get("count", 1)
    if isinstance(count, bool) or not isinstance(count, int) or not (1 <= count <= 5):
        return False, "count must be an integer between 1 and 5"

    moved = ""
    if args.get("x") is not None or args.get("y") is not None:
        x, err = _mouse_coord(args, "x")
        if err:
            return False, "give both x and y, or neither (%s)" % err
        y, err = _mouse_coord(args, "y")
        if err:
            return False, "give both x and y, or neither (%s)" % err
        ok, err = _move_pointer(x, y)
        if not ok:
            return False, err
        moved = " at %d,%d" % (x, y)

    cmd = ["click"]
    if count > 1:
        cmd += ["-r", str(count), "-D", "60"]
    cmd.append(_button_code(button, "click"))
    ok, err = _ydotool(cmd)
    if not ok:
        return False, err
    label = {"left": "Left", "right": "Right", "middle": "Middle"}[button]
    times = " ×%d" % count if count > 1 else ""
    return True, "%s-clicked%s%s." % (label, times, moved)


def tool_mouse_scroll(args):
    direction = str(args.get("direction") or "down").strip().lower()
    amount = args.get("amount", 3)
    if isinstance(amount, bool) or not isinstance(amount, int) or not (1 <= amount <= 50):
        return False, "amount must be an integer between 1 and 50"
    axis = {
        "up": (0, amount),
        "down": (0, -amount),
        "right": (amount, 0),
        "left": (-amount, 0),
    }
    if direction not in axis:
        return False, "direction must be up, down, left or right"
    dx, dy = axis[direction]
    ok, err = _ydotool(["mousemove", "--wheel", "-x", str(dx), "-y", str(dy)])
    if not ok:
        return False, err
    return True, "Scrolled %s by %d." % (direction, amount)


def tool_mouse_drag(args):
    """Press a mouse button, drag to a target coordinate, then release."""
    button = str(args.get("button") or "left").strip().lower()
    if button not in MOUSE_BUTTONS:
        return False, "button must be left, right or middle"
    to_x, err = _mouse_coord(args, "to_x")
    if err:
        return False, err
    to_y, err = _mouse_coord(args, "to_y")
    if err:
        return False, err
    has_from = args.get("from_x") is not None or args.get("from_y") is not None
    from_x = from_y = None
    if has_from:
        from_x, err = _mouse_coord(args, "from_x")
        if err:
            return False, "give both from_x and from_y, or neither (%s)" % err
        from_y, err = _mouse_coord(args, "from_y")
        if err:
            return False, "give both from_x and from_y, or neither (%s)" % err
        ok, err = _move_pointer(from_x, from_y)
        if not ok:
            return False, err
    else:
        current = _cursor_position()
        if current:
            from_x, from_y = current

    duration = args.get("duration", 0.35)
    if isinstance(duration, bool) or not isinstance(duration, (int, float)):
        return False, "duration must be a number of seconds"
    if not (0.05 <= float(duration) <= 3.0):
        return False, "duration must be between 0.05 and 3 seconds"
    duration = float(duration)

    ok, err = _ydotool(["click", _button_code(button, "down")])
    if not ok:
        return False, err
    move_ok, move_err = True, ""
    try:
        steps = max(2, min(20, int(duration * 24)))
        # Smooth movement through intermediate positions: many apps treat a
        # single teleport as a click rather than a drag.
        for step in range(1, steps + 1):
            if from_x is not None and from_y is not None:
                x = int(round(from_x + (to_x - from_x) * step / steps))
                y = int(round(from_y + (to_y - from_y) * step / steps))
            else:
                x, y = to_x, to_y
            ok, err = _move_pointer(x, y)
            if not ok:
                move_ok, move_err = False, err
                break
            time.sleep(duration / steps)
    finally:
        rel_ok, rel_err = _ydotool(["click", _button_code(button, "up")])

    if not move_ok:
        return False, move_err
    if not rel_ok:
        return False, rel_err
    origin = ("from %d,%d " % (from_x, from_y)
              if from_x is not None and from_y is not None else "")
    return True, "Dragged the %s button %sto %d,%d over %.2fs." % (
        button, origin, to_x, to_y, duration
    )


# Linux input key codes, independent of the active keyboard layout. Names are
# case-insensitive; single characters are mapped below as well.
_KEY_CODES = {
    "esc": 1, "escape": 1,
    "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
    "minus": 12, "-": 12, "equal": 13, "=": 13,
    "backspace": 14, "tab": 15,
    "q": 16, "w": 17, "e": 18, "r": 19, "t": 20, "y": 21, "u": 22, "i": 23, "o": 24, "p": 25,
    "leftbrace": 26, "[": 26, "leftbracket": 26,
    "rightbrace": 27, "]": 27, "rightbracket": 27,
    "enter": 28, "return": 28,
    "leftctrl": 29, "leftcontrol": 29,
    "a": 30, "s": 31, "d": 32, "f": 33, "g": 34, "h": 35, "j": 36, "k": 37, "l": 38,
    "semicolon": 39, ";": 39, "apostrophe": 40, "'": 40, "quote": 40,
    "grave": 41, "`": 41, "backtick": 41,
    "leftshift": 42,
    "backslash": 43, "\\": 43,
    "z": 44, "x": 45, "c": 46, "v": 47, "b": 48, "n": 49, "m": 50,
    "comma": 51, ",": 51, "dot": 52, ".": 52, "period": 52,
    "slash": 53, "/": 53,
    "rightshift": 54,
    "kpasterisk": 55,
    "leftalt": 56, "alt": 56,
    "space": 57, "spacebar": 57,
    "capslock": 58,
    "f1": 59, "f2": 60, "f3": 61, "f4": 62, "f5": 63, "f6": 64,
    "f7": 65, "f8": 66, "f9": 67, "f10": 68,
    "numlock": 69, "scrolllock": 70,
    "f11": 87, "f12": 88,
    "rightctrl": 97, "rightcontrol": 97,
    "kpenter": 96, "sysrq": 99,
    "rightalt": 100, "altgr": 100,
    "home": 102, "up": 103, "pageup": 104, "left": 105, "right": 106,
    "end": 107, "down": 108, "pagedown": 109, "insert": 110, "delete": 111, "del": 111,
    "mute": 113, "volumeup": 115, "volumedown": 114, "power": 116,
    "pause": 119, "print": 99, "printscreen": 99, "sysrq": 99,
    "leftmeta": 125, "super": 125, "meta": 125, "win": 125, "leftsuper": 125,
    "rightmeta": 126, "rightsuper": 126, "menu": 127,
}
# Modifier aliases used in "ctrl+shift+t"-style combinations.
_KEY_MODIFIERS = {
    "ctrl": 29, "control": 29, "leftctrl": 29, "leftcontrol": 29, "rightctrl": 97,
    "shift": 42, "leftshift": 42, "rightshift": 54,
    "alt": 56, "leftalt": 56, "rightalt": 100, "altgr": 100,
    "super": 125, "meta": 125, "win": 125, "leftmeta": 125, "leftsuper": 125,
    "rightmeta": 126, "rightsuper": 126,
}
# Characters that need Shift on a US layout: char -> base key name.
_SHIFTED_CHARS = {
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6",
    "&": "7", "*": "8", "(": "9", ")": "0",
    "_": "minus", "+": "equal", "{": "leftbrace", "}": "rightbrace",
    "|": "backslash", ":": "semicolon", '"': "apostrophe",
    "<": "comma", ">": "dot", "?": "slash", "~": "grave",
}


def _parse_key_combo(raw):
    """Resolve 'ctrl+shift+t' or 'enter' into (modifier codes, key codes)."""
    text = str(raw or "").strip()
    if not text:
        raise ValueError("keys is required")
    if len(text) > 120:
        raise ValueError("keys is too long")
    tokens = [t.strip() for t in text.split("+")]
    if any(not t for t in tokens):
        raise ValueError("keys contains an empty token (use key names like plus for +)")
    mods = []
    keys = []
    for token in tokens:
        low = token.lower()
        if low in _KEY_MODIFIERS:
            code = _KEY_MODIFIERS[low]
            if code not in mods:
                mods.append(code)
            continue
        if low == "plus":
            if 42 not in mods:
                mods.append(42)
            keys.append(_KEY_CODES["equal"])
            continue
        if len(token) == 1 and token in _SHIFTED_CHARS:
            base = _KEY_CODES[_SHIFTED_CHARS[token]]
            if 42 not in mods:
                mods.append(42)
            keys.append(base)
            continue
        if (len(token) == 1 and token.isalpha() and token.isupper()
                and token.lower() in _KEY_CODES):
            if 42 not in mods:
                mods.append(42)
            keys.append(_KEY_CODES[token.lower()])
            continue
        if low in _KEY_CODES:
            keys.append(_KEY_CODES[low])
            continue
        raise ValueError("unknown key name: %s" % token)
    if not mods and not keys:
        raise ValueError("keys is required")
    return mods, keys


def _hold_keys(request_id, codes):
    if not request_id:
        return
    with _held_keys_lock:
        held = _held_keys.setdefault(request_id, [])
        for code in codes:
            if code not in held:
                held.append(code)


def _release_tracked_keys(request_id, codes):
    if not request_id:
        return
    with _held_keys_lock:
        held = _held_keys.get(request_id)
        if not held:
            return
        drop = set(codes)
        remaining = [code for code in held if code not in drop]
        if remaining:
            _held_keys[request_id] = remaining
        else:
            _held_keys.pop(request_id, None)


def release_held_keys(request_id):
    """Release any keys this request left held, newest first."""
    if not request_id:
        return
    with _held_keys_lock:
        codes = _held_keys.pop(request_id, [])
        others = set()
        for other_id, other_codes in _held_keys.items():
            if other_id != request_id:
                others.update(other_codes)
    release = [code for code in reversed(codes) if code not in others]
    if release:
        _ydotool(
            ["key", "-d", "18"] + ["%d:0" % code for code in release]
        )


def tool_keyboard_type(args):
    text = args.get("text")
    if text is None:
        return False, "text is required"
    if not isinstance(text, str):
        text = str(text)
    if not text:
        return False, "text is required"
    if len(text) > 8000:
        return False, "text is too long (max 8000 characters)"
    timeout = max(10, min(120, len(text) * 0.02 + 5))
    ok, err = _ydotool(
        ["type", "-d", "6", "-H", "6", "-f", "-"],
        timeout=timeout,
        input_text=text,
    )
    if not ok:
        return False, err
    return True, "Typed %d characters." % len(text)


def tool_keyboard_key(args):
    raw = args.get("keys")
    if raw is None:
        raw = args.get("key") or ""
    if isinstance(raw, list):
        raw = "+".join(str(v) for v in raw)
    try:
        mods, keys = _parse_key_combo(raw)
    except ValueError as exc:
        return False, str(exc)
    action = str(args.get("action") or "tap").strip().lower()
    if action in ("press", "click"):
        action = "tap"
    if action not in ("tap", "down", "up"):
        return False, "action must be tap, down or up"
    repeat = args.get("repeat", 1)
    if isinstance(repeat, bool) or not isinstance(repeat, int) or not (1 <= repeat <= 20):
        return False, "repeat must be an integer between 1 and 20"
    if action != "tap" and repeat != 1:
        return False, "repeat can only be used with action tap"

    tokens = []
    if action == "tap":
        seq = [m for m in mods] + [k for k in keys]
        down = [code for code in seq]
        up = list(reversed(down))
        for _ in range(repeat):
            tokens.extend("%d:1" % c for c in down)
            tokens.extend("%d:0" % c for c in up)
    elif action == "down":
        tokens.extend("%d:1" % c for c in (mods + keys))
    else:
        tokens.extend("%d:0" % c for c in reversed(mods + keys))

    cmd = ["key", "-d", "18"] + tokens
    ok, err = _ydotool(cmd)
    if not ok:
        return False, err
    request_id = getattr(_tool_ctx, "request_id", "") or ""
    if action == "down":
        _hold_keys(request_id, mods + keys)
    elif action == "up":
        _release_tracked_keys(request_id, mods + keys)
    label = str(raw).strip()
    times = " ×%d" % repeat if repeat > 1 else ""
    verb = {"tap": "Pressed", "down": "Held down", "up": "Released"}[action]
    return True, "%s %s%s." % (verb, label, times)


# ───────────────────────────── FastAct (batch actions) ─────────────────────────────
#
# The model can send a structured sequence of input actions to the persistent
# Rust service (`hexin agent fastact serve`). The daemon validates the whole
# sequence before an approval card is shown, enforces the existing feature and
# approval settings, marks `sensitive` steps as always requiring approval, and
# streams cancellation to the service. The service executes the batch locally
# through ydotoold (no process per action) and returns structured results with
# dispatch / input / screenshot / total timings.

FASTACT_MAX_ACTIONS = 50
FASTACT_MAX_TEXT = 8000
FASTACT_DEFAULT_TIMEOUT = 15.0
FASTACT_MAX_TIMEOUT = 120.0
FASTACT_STEP_FIELDS = {
    "move": {"x", "y"},
    "click": {"x", "y", "button", "count"},
    "scroll": {"direction", "amount"},
    "drag": {"from_x", "from_y", "to_x", "to_y", "button", "duration"},
    "type": {"text"},
    "key": {"keys", "key", "mode", "repeat"},
    "wait": {"seconds"},
    "screenshot": {"region", "monitor", "expect"},
}


def _fastact_is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _fastact_coord(value, key):
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("%s must be an integer" % key)
    if value < 0 or value > 100000:
        raise ValueError("%s is out of range" % key)
    return value


def _fastact_validate_step(step):
    if not isinstance(step, dict):
        raise ValueError("each action must be an object")
    kind = step.get("action")
    if not isinstance(kind, str) or not kind.strip():
        raise ValueError("action is required and must be a string")
    kind = kind.strip().lower()
    if kind not in FASTACT_STEP_FIELDS:
        raise ValueError(
            "unsupported action `%s` (use move, click, scroll, drag, type, key, "
            "wait or screenshot)" % kind
        )
    allowed = FASTACT_STEP_FIELDS[kind]
    for field in step:
        if field not in allowed and field not in ("action", "sensitive"):
            raise ValueError("unsupported field `%s`" % field)
    if "sensitive" in step and not isinstance(step.get("sensitive"), bool):
        raise ValueError("sensitive must be true or false")
    sensitive = step.get("sensitive") is True
    out = {"action": kind}
    if sensitive:
        out["sensitive"] = True

    if kind == "move":
        if "x" not in step or "y" not in step:
            raise ValueError("x and y are required")
        out["x"] = _fastact_coord(step.get("x"), "x")
        out["y"] = _fastact_coord(step.get("y"), "y")
    elif kind == "click":
        has_x = step.get("x") is not None
        has_y = step.get("y") is not None
        if has_x != has_y:
            raise ValueError("give both x and y, or neither")
        if has_x:
            out["x"] = _fastact_coord(step.get("x"), "x")
            out["y"] = _fastact_coord(step.get("y"), "y")
        button = step.get("button") if step.get("button") is not None else "left"
        if not isinstance(button, str) or button.strip().lower() not in ("left", "right", "middle"):
            raise ValueError("button must be left, right or middle")
        out["button"] = button.strip().lower()
        count = step.get("count", 1)
        if count is None:
            count = 1
        if isinstance(count, bool) or not isinstance(count, int) or not (1 <= count <= 5):
            raise ValueError("count must be an integer between 1 and 5")
        out["count"] = count
    elif kind == "scroll":
        direction = step.get("direction") if step.get("direction") is not None else "down"
        if not isinstance(direction, str) or direction.strip().lower() not in ("up", "down", "left", "right"):
            raise ValueError("direction must be up, down, left or right")
        out["direction"] = direction.strip().lower()
        amount = step.get("amount", 3)
        if amount is None:
            amount = 3
        if isinstance(amount, bool) or not isinstance(amount, int) or not (1 <= amount <= 50):
            raise ValueError("amount must be an integer between 1 and 50")
        out["amount"] = amount
    elif kind == "drag":
        if step.get("to_x") is None or step.get("to_y") is None:
            raise ValueError("to_x and to_y are required")
        out["to_x"] = _fastact_coord(step.get("to_x"), "to_x")
        out["to_y"] = _fastact_coord(step.get("to_y"), "to_y")
        has_from = step.get("from_x") is not None or step.get("from_y") is not None
        if has_from:
            if step.get("from_x") is None or step.get("from_y") is None:
                raise ValueError("give both from_x and from_y, or neither")
            out["from_x"] = _fastact_coord(step.get("from_x"), "from_x")
            out["from_y"] = _fastact_coord(step.get("from_y"), "from_y")
        button = step.get("button") if step.get("button") is not None else "left"
        if not isinstance(button, str) or button.strip().lower() not in ("left", "right", "middle"):
            raise ValueError("button must be left, right or middle")
        out["button"] = button.strip().lower()
        duration = step.get("duration", 0.35)
        if duration is None:
            duration = 0.35
        if not _fastact_is_number(duration):
            raise ValueError("duration must be a number of seconds")
        if not (0.05 <= float(duration) <= 3.0):
            raise ValueError("duration must be between 0.05 and 3 seconds")
        out["duration"] = float(duration)
    elif kind == "type":
        text = step.get("text")
        if not isinstance(text, str) or not text:
            raise ValueError("text is required")
        if len(text) > FASTACT_MAX_TEXT:
            raise ValueError("text is too long (max %d characters)" % FASTACT_MAX_TEXT)
        for ch in text:
            if not (ch in "\n\t" or " " <= ch <= "~"):
                raise ValueError("unsupported character `%s` in text" % ch)
        out["text"] = text
    elif kind == "key":
        raw = step.get("keys")
        if raw is None:
            raw = step.get("key")
        if isinstance(raw, list):
            raw = "+".join(str(v) for v in raw)
        if not isinstance(raw, str) or not raw.strip():
            raise ValueError("keys is required")
        try:
            _parse_key_combo(raw)
        except ValueError as exc:
            raise ValueError(str(exc))
        out["keys"] = raw.strip()
        mode = step.get("mode") if step.get("mode") is not None else "tap"
        if not isinstance(mode, str) or mode.strip().lower() not in ("tap", "press", "click", "down", "up"):
            raise ValueError("mode must be tap, down or up")
        mode = mode.strip().lower()
        out["mode"] = "tap" if mode in ("press", "click") else mode
        repeat = step.get("repeat", 1)
        if repeat is None:
            repeat = 1
        if isinstance(repeat, bool) or not isinstance(repeat, int) or not (1 <= repeat <= 20):
            raise ValueError("repeat must be an integer between 1 and 20")
        if out["mode"] != "tap" and repeat != 1:
            raise ValueError("repeat can only be used with mode tap")
        out["repeat"] = repeat
    elif kind == "wait":
        seconds = step.get("seconds", 0.5)
        if seconds is None:
            seconds = 0.5
        if not _fastact_is_number(seconds):
            raise ValueError("seconds must be a number")
        if not (0.0 <= float(seconds) <= 30.0):
            raise ValueError("seconds must be between 0 and 30")
        out["seconds"] = float(seconds)
    elif kind == "screenshot":
        region = step.get("region")
        if region is not None:
            if not isinstance(region, str) or not re.fullmatch(r"\d+,\d+ \d+x\d+", region.strip()):
                raise ValueError("region must look like `100,100 800x600`")
            out["region"] = region.strip()
        monitor = step.get("monitor")
        if monitor is not None:
            if not isinstance(monitor, str) or not re.fullmatch(r"[A-Za-z0-9._:-]+", monitor.strip()):
                raise ValueError("monitor contains invalid characters")
            out["monitor"] = monitor.strip()
        expect = step.get("expect")
        if expect is not None:
            if not isinstance(expect, str) or expect.strip().lower() not in ("changed", "same"):
                raise ValueError("expect must be `changed` or `same`")
            out["expect"] = expect.strip().lower()
    return out


def validate_run_actions(args):
    """Validate a run_actions request. Returns (ok, error, normalized)."""
    try:
        if not isinstance(args, dict):
            raise ValueError("run_actions arguments must be an object")
        for field in args:
            if field not in ("actions", "timeout"):
                raise ValueError("unsupported field `%s` in run_actions" % field)
        raw = args.get("actions")
        if not isinstance(raw, list) or not raw:
            raise ValueError("actions must be a non-empty list")
        if len(raw) > FASTACT_MAX_ACTIONS:
            raise ValueError("too many actions (max %d)" % FASTACT_MAX_ACTIONS)
        timeout = args.get("timeout", FASTACT_DEFAULT_TIMEOUT)
        if timeout is None:
            timeout = FASTACT_DEFAULT_TIMEOUT
        if not _fastact_is_number(timeout):
            raise ValueError("timeout must be a number of seconds")
        timeout = float(timeout)
        if not (0.1 <= timeout <= FASTACT_MAX_TIMEOUT):
            raise ValueError("timeout must be between 0.1 and %d seconds" % int(FASTACT_MAX_TIMEOUT))
        actions = []
        for index, step in enumerate(raw):
            try:
                actions.append(_fastact_validate_step(step))
            except ValueError as exc:
                raise ValueError("action %d: %s" % (index + 1, exc))
    except ValueError as exc:
        return False, str(exc), None
    return True, "", {"actions": actions, "timeout": timeout}


def run_actions_sensitive(actions):
    """True when any step is marked sensitive and must always ask approval."""
    if not isinstance(actions, list):
        return False
    return any(isinstance(step, dict) and step.get("sensitive") is True for step in actions)


def fastact_socket_path():
    override = os.environ.get("HEXIN_FASTACT_SOCKET")
    if override:
        return override
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime:
        return os.path.join(runtime, "hexin-fastact.sock")
    return "/tmp/hexin-fastact-%d.sock" % os.getuid()


def _hexin_binary():
    found = shutil.which("hexin")
    if found:
        return found
    for candidate in (os.path.expanduser("~/.local/bin/hexin"), "/usr/bin/hexin"):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


_fastact_spawn_lock = threading.Lock()


def _fastact_connect():
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(1.0)
    try:
        sock.connect(fastact_socket_path())
        return sock
    except OSError:
        try:
            sock.close()
        except OSError:
            pass
        raise


def ensure_fastact_service():
    """Start the persistent Rust FastAct service if it is not running."""
    try:
        sock = _fastact_connect()
        sock.close()
        return True
    except OSError:
        pass
    with _fastact_spawn_lock:
        try:
            sock = _fastact_connect()
            sock.close()
            return True
        except OSError:
            pass
        binary = _hexin_binary()
        if not binary:
            return False
        try:
            subprocess.Popen(
                [binary, "agent", "fastact", "serve"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except OSError:
            return False
        deadline = time.time() + 3.0
        while time.time() < deadline:
            try:
                sock = _fastact_connect()
                sock.close()
                return True
            except OSError:
                time.sleep(0.05)
    return False


def _fastact_send(req, read_timeout=1.0):
    sock = _fastact_connect()
    try:
        sock.settimeout(read_timeout)
        sock.sendall((json.dumps(req, ensure_ascii=False) + "\n").encode("utf-8"))
        buf = b""
        while b"\n" not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
        if not buf.strip():
            raise OSError("FastAct service closed the connection")
        return json.loads(buf.split(b"\n", 1)[0].decode("utf-8", "replace"))
    finally:
        try:
            sock.close()
        except OSError:
            pass


def _fastact_cancel(run_id):
    try:
        _fastact_send({"type": "cancel", "id": run_id}, read_timeout=0.5)
    except Exception:  # noqa: BLE001
        pass


def _fastact_execute(request_id, actions, timeout):
    """Send a validated batch to the Rust service and wait for its result.

    Returns None when the service cannot be reached (the caller falls back to
    the in-process executor). Cancellation from the chat UI is forwarded to the
    service as soon as it is observed.
    """
    if request_id and is_cancelled(request_id):
        return {
            "ok": False,
            "status": "cancelled",
            "error": "Cancelled by the user.",
            "results": [],
            "screenshots": [],
            "lastScreenshot": "",
            "totalMs": 0.0,
            "engine": "fastact-rs",
        }
    if not ensure_fastact_service():
        return None
    run_id = "fa-%d" % time.time_ns()
    try:
        sock = _fastact_connect()
    except OSError:
        return None
    try:
        sock.settimeout(2.0)
        payload = json.dumps({
            "type": "run",
            "id": run_id,
            "actions": actions,
            "timeout": timeout,
        }, ensure_ascii=False) + "\n"
        sock.sendall(payload.encode("utf-8"))
        deadline = time.monotonic() + timeout + 5.0
        buf = b""
        cancel_sent = False
        while b"\n" not in buf:
            if time.monotonic() > deadline:
                _fastact_cancel(run_id)
                raise TimeoutError("FastAct service did not answer in time")
            if not cancel_sent and request_id and is_cancelled(request_id):
                _fastact_cancel(run_id)
                cancel_sent = True
            ready, _, _ = select.select([sock], [], [], 0.05)
            if not ready:
                continue
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
        if not buf.strip():
            raise OSError("FastAct service closed the connection")
        return json.loads(buf.split(b"\n", 1)[0].decode("utf-8", "replace"))
    finally:
        try:
            sock.close()
        except OSError:
            pass


def _fastact_metrics(result):
    entries = result.get("results") or []
    return {
        "engine": result.get("engine") or "fastact",
        "status": result.get("status") or "failed",
        "batches": 1,
        "actions": len(entries),
        "dispatchMs": round(sum(float(e.get("dispatchMs") or 0) for e in entries), 3),
        "inputMs": round(sum(float(e.get("inputMs") or 0) for e in entries), 3),
        "screenshotMs": round(sum(float(e.get("screenshotMs") or 0) for e in entries), 3),
        "totalMs": round(float(result.get("totalMs") or 0), 3),
    }


def _fastact_local(request_id, actions, timeout):
    """In-process fallback when the Rust FastAct service is unavailable."""
    started = time.monotonic()
    deadline = started + timeout
    results = []
    screenshots = []
    previous_hash = None
    status = "completed"
    error = ""

    for index, step in enumerate(actions):
        if request_id and is_cancelled(request_id):
            status = "cancelled"
            error = "Cancelled by the user."
            break
        if time.monotonic() >= deadline:
            status = "timeout"
            error = "The action batch timed out."
            break
        kind = step["action"]
        t0 = time.monotonic()
        input_start = t0
        shot_ms = 0.0
        ok = True
        detail = ""
        image = None
        if kind == "move":
            ok, detail = tool_mouse_move({"x": step["x"], "y": step["y"]})
        elif kind == "click":
            click_args = {"button": step["button"], "count": step["count"]}
            if "x" in step:
                click_args["x"] = step["x"]
                click_args["y"] = step["y"]
            ok, detail = tool_mouse_click(click_args)
        elif kind == "scroll":
            ok, detail = tool_mouse_scroll({"direction": step["direction"], "amount": step["amount"]})
        elif kind == "drag":
            drag_args = {"to_x": step["to_x"], "to_y": step["to_y"],
                         "button": step["button"], "duration": step["duration"]}
            if "from_x" in step:
                drag_args["from_x"] = step["from_x"]
                drag_args["from_y"] = step["from_y"]
            ok, detail = tool_mouse_drag(drag_args)
        elif kind == "type":
            ok, detail = tool_keyboard_type({"text": step["text"]})
        elif kind == "key":
            ok, detail = tool_keyboard_key({"keys": step["keys"],
                                            "action": step["mode"],
                                            "repeat": step["repeat"]})
        elif kind == "wait":
            end = time.monotonic() + step["seconds"]
            while time.monotonic() < end:
                if request_id and is_cancelled(request_id):
                    status = "cancelled"
                    error = "Cancelled by the user."
                    ok = False
                    detail = error
                    break
                if time.monotonic() >= deadline:
                    status = "timeout"
                    error = "The action batch timed out."
                    ok = False
                    detail = error
                    break
                time.sleep(0.02)
            if ok:
                detail = "Waited %.2fs." % step["seconds"]
        elif kind == "screenshot":
            ss = time.monotonic()
            shot_args = {}
            if "region" in step:
                shot_args["region"] = step["region"]
            if "monitor" in step:
                shot_args["monitor"] = step["monitor"]
            ok, detail, image = tool_screenshot(shot_args)
            shot_ms = (time.monotonic() - ss) * 1000.0
            if ok:
                path = image["path"]
                try:
                    with open(path, "rb") as handle:
                        digest = hashlib.sha256(handle.read()).hexdigest()
                except OSError:  # pragma: no cover - file just written
                    digest = ""
                expect = step.get("expect")
                if expect == "same" and previous_hash is None:
                    ok = False
                    detail = "expect `same` needs an earlier screenshot in the same batch"
                elif expect == "changed" and previous_hash is not None and digest == previous_hash:
                    ok = False
                    detail = "Verification failed: screen did not change as expected: %s" % path
                elif expect == "same" and digest != previous_hash:
                    ok = False
                    detail = "Verification failed: screen changed unexpectedly: %s" % path
                previous_hash = digest
                screenshots.append(path)
        if kind in ("move", "click", "scroll", "drag", "type", "key"):
            input_ms = (time.monotonic() - input_start) * 1000.0
        else:
            input_ms = 0.0
        entry = {
            "index": index,
            "action": kind,
            "ok": bool(ok),
            "detail": detail,
            "dispatchMs": 0.0,
            "inputMs": round(input_ms, 3),
            "screenshotMs": round(shot_ms, 3),
            "totalMs": round((time.monotonic() - t0) * 1000.0, 3),
        }
        results.append(entry)
        if not ok:
            if status == "completed":
                if kind == "screenshot" and "Verification failed" in detail:
                    status = "verify_failed"
                else:
                    status = "failed"
                error = detail
            break
    if status == "completed" and request_id and is_cancelled(request_id):
        status = "cancelled"
        error = "Cancelled by the user."
    out = {
        "ok": status == "completed",
        "status": status,
        "totalMs": round((time.monotonic() - started) * 1000.0, 3),
        "results": results,
        "screenshots": screenshots,
        "lastScreenshot": screenshots[-1] if screenshots else "",
        "engine": "fastact-py",
    }
    if error:
        out["error"] = error
    return out


def tool_run_actions(args):
    """Execute a validated action batch locally (FastAct)."""
    ok, err, normalized = validate_run_actions(args)
    if not ok:
        return False, "Refused: " + err
    request_id = getattr(_tool_ctx, "request_id", "") or ""
    actions = normalized["actions"]
    timeout = normalized["timeout"]
    service_error = ""
    result = None
    try:
        result = _fastact_execute(request_id, actions, timeout)
    except Exception as exc:  # noqa: BLE001
        service_error = str(exc)
        result = None
    if isinstance(result, dict) and result.get("status") == "invalid":
        return False, "Refused: " + str(result.get("error") or "invalid action sequence")
    if not isinstance(result, dict):
        result = _fastact_local(request_id, actions, timeout)
    metrics = _fastact_metrics(result)
    if hasattr(_tool_ctx, "fastact_metrics") and isinstance(_tool_ctx.fastact_metrics, list):
        _tool_ctx.fastact_metrics.append(metrics)

    entries = result.get("results") or []
    completed = sum(1 for entry in entries if entry.get("ok"))
    lines = ["FastAct %s: %d/%d actions (%.1f ms total, %.1f ms input, %.1f ms dispatch, %.1f ms screenshots)" % (
        result.get("status") or "failed",
        completed,
        len(actions),
        metrics["totalMs"],
        metrics["inputMs"],
        metrics["dispatchMs"],
        metrics["screenshotMs"],
    )]
    for entry in entries:
        lines.append("  %d. %s %s - %s [dispatch %.1fms, input %.1fms, screenshot %.1fms]" % (
            int(entry.get("index", 0)) + 1,
            entry.get("action", "action"),
            "ok" if entry.get("ok") else "FAILED",
            entry.get("detail") or "",
            float(entry.get("dispatchMs") or 0),
            float(entry.get("inputMs") or 0),
            float(entry.get("screenshotMs") or 0),
        ))
    if result.get("error") and result.get("status") != "completed":
        lines.append("Error: " + str(result.get("error")))
    if service_error:
        lines.append("Note: FastAct service unavailable (%s); used the local fallback." % service_error)
    lines.append("Metrics: " + json.dumps(metrics, sort_keys=True))

    image = None
    last = result.get("lastScreenshot") or ""
    if last and os.path.isfile(last):
        try:
            image = image_from_path(last)
        except Exception:  # noqa: BLE001
            image = None
    return bool(result.get("ok")), "\n".join(lines), image


def tool_write_file(args):
    path = _resolve(args.get("path"))
    content = args.get("content")
    if content is None:
        return False, "content is required"
    if not isinstance(content, str):
        content = str(content)
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(content)
    return True, "Wrote %d bytes to %s" % (len(content.encode("utf-8")), path)


def tool_edit_file(args):
    path = _resolve(args.get("path"))
    old = args.get("old_string")
    new = args.get("new_string")
    if old is None or new is None:
        return False, "old_string and new_string are required"
    old = old if isinstance(old, str) else str(old)
    new = new if isinstance(new, str) else str(new)
    if not old:
        return False, "old_string must not be empty"
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        data = f.read()
    count = data.count(old)
    if count == 0:
        return False, "old_string was not found in %s. Read the file and copy the exact text." % path
    if count > 1:
        return False, "old_string occurs %d times in %s. Include more surrounding text so it is unique." % (count, path)
    line_no = data[:data.find(old)].count("\n") + 1
    data = data.replace(old, new, 1)
    with open(path, "w", encoding="utf-8") as f:
        f.write(data)
    # Show the model exactly what changed. Without this it has to remember the
    # whole file, and on a revert it can drift into undoing the same line twice.
    diff_lines = ["- " + line for line in old.splitlines()]
    diff_lines += ["+ " + line for line in new.splitlines()]
    diff = "\n".join(diff_lines[:40])
    if len(diff_lines) > 40:
        diff += "\n… (diff truncated)"
    return True, "Edited %s at line %d (1 replacement).\n%s" % (path, line_no, diff)


def tool_create_project(args):
    path = project_path(args.get("name"))
    existed = os.path.isdir(path)
    if existed:
        return True, "Project already exists: %s" % path
    if os.path.exists(path):
        return False, "%s exists but is not a directory." % path
    os.makedirs(path, exist_ok=True)
    return True, "Created project: %s" % path


def tool_run_command(args):
    command = (args.get("command") or "").strip()
    if not command:
        return False, "command is required"
    try:
        cwd = resolve_cwd(args.get("cwd"))
    except ValueError as exc:
        return False, str(exc)
    result = exec_command(command, args.get("timeout") or 300, cwd=cwd)
    body = result["output"]
    if cwd:
        body = "Working directory: %s\n%s" % (cwd, body)
    if result["exitCode"] is not None:
        body = "Exit code: %s\n%s" % (result["exitCode"], body)
    return result["ok"], body


MAX_PLAN_STEPS = 30
MAX_PLAN_TITLE = 240
PLAN_STATUS_ALIASES = {
    "pending": "pending",
    "todo": "pending",
    "not_started": "pending",
    "next": "pending",
    "in_progress": "in_progress",
    "inprogress": "in_progress",
    "active": "in_progress",
    "doing": "in_progress",
    "working": "in_progress",
    "completed": "completed",
    "complete": "completed",
    "done": "completed",
    "finished": "completed",
}


def normalize_plan_steps(args):
    """Validate and normalise an update_plan argument list.

    Returns a fresh list of {"title", "status"} dicts or raises ValueError with
    a message the model can act on.
    """
    raw = args.get("steps") if isinstance(args, dict) else None
    if not isinstance(raw, list) or not raw:
        raise ValueError("steps must be a non-empty list of {title, status} objects")
    if len(raw) > MAX_PLAN_STEPS:
        raise ValueError("steps may contain at most %d tasks" % MAX_PLAN_STEPS)
    steps = []
    in_progress = 0
    for index, item in enumerate(raw, 1):
        if not isinstance(item, dict):
            raise ValueError("step %d must be an object with title and status" % index)
        title = item.get("title")
        if not isinstance(title, str) or not title.strip():
            title = item.get("content")
        if not isinstance(title, str) or not title.strip():
            raise ValueError("step %d needs a non-empty title" % index)
        title = re.sub(r"\s+", " ", title).strip()
        if len(title) > MAX_PLAN_TITLE:
            raise ValueError(
                "step %d title is too long (max %d characters)"
                % (index, MAX_PLAN_TITLE)
            )
        raw_status = item.get("status", "pending")
        key = re.sub(r"[\s-]+", "_", str(raw_status or "pending").strip().lower())
        status = PLAN_STATUS_ALIASES.get(key)
        if not status:
            raise ValueError(
                "step %d has invalid status `%s`; use pending, in_progress or "
                "completed" % (index, raw_status)
            )
        if status == "in_progress":
            in_progress += 1
        steps.append({"title": title, "status": status})
    if in_progress > 1:
        raise ValueError(
            "only one step may be in_progress at a time; mark the rest pending "
            "or completed"
        )
    return steps


def format_plan_output(steps):
    marks = {"completed": "[x]", "in_progress": "[~]", "pending": "[ ]"}
    done = sum(1 for step in steps if step["status"] == "completed")
    lines = ["Task list updated (%d/%d completed):" % (done, len(steps))]
    for index, step in enumerate(steps, 1):
        lines.append("%d. %s %s" % (index, marks[step["status"]], step["title"]))
    return "\n".join(lines)


def tool_update_plan(args):
    try:
        steps = normalize_plan_steps(args)
    except ValueError as exc:
        return False, str(exc)
    return True, format_plan_output(steps)


def preflight_change(name, args):
    """Validate a write/edit before asking the user to approve it.

    Returns (ok, message, path, result_hash). A failure here is fed straight
    back to the model: an edit that cannot apply (stale old_string, duplicate
    match, no change) must not produce an approval card the user has to reject.
    """
    if name == "create_project":
        try:
            path = project_path(args.get("name"))
        except ValueError as exc:
            return False, str(exc), None, None
        if os.path.exists(path) and not os.path.isdir(path):
            return False, "%s exists but is not a directory." % path, path, None
        return True, "", path, None

    try:
        path = _resolve(args.get("path"))
    except Exception as exc:  # noqa: BLE001
        return False, str(exc), None, None

    if name == "write_file":
        content = args.get("content")
        if content is None:
            return False, "content is required", path, None
        if not isinstance(content, str):
            content = str(content)
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                current = f.read()
        except OSError:
            current = None
        if current == content:
            return False, "No change: %s already has exactly this content." % path, path, None
        return True, "", path, hashlib.sha256(content.encode("utf-8")).hexdigest()

    if name == "edit_file":
        old = args.get("old_string")
        new = args.get("new_string")
        if old is None or new is None:
            return False, "old_string and new_string are required", path, None
        old = old if isinstance(old, str) else str(old)
        new = new if isinstance(new, str) else str(new)
        if not old:
            return False, "old_string must not be empty", path, None
        if old == new:
            return False, "old_string and new_string are identical; nothing to change.", path, None
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                data = f.read()
        except OSError as exc:
            return False, "Cannot read %s: %s" % (path, exc), path, None
        count = data.count(old)
        if count == 0:
            return False, "old_string was not found in %s. Read the file and copy the exact text." % path, path, None
        if count > 1:
            return False, "old_string occurs %d times in %s. Include more surrounding text so it is unique." % (count, path), path, None
        return True, "", path, hashlib.sha256(data.replace(old, new, 1).encode("utf-8")).hexdigest()

    return True, "", None, None


# ───────────────── Hyprland 0.57 dispatcher guard ─────────────────
#
# Hyprland 0.57 parses `hyprctl dispatch` as a Lua expression. Legacy words
# (`workspace 3`, `killactive`, `exec kitty`, ...) now fail with a syntax error.
# The machine context tells the model to use `hl.dsp.*`, but a model can still
# forget. Rewrite the common legacy forms before the approval card, and refuse
# the rest instead of running a command that cannot work.

_LUA_DIRECTIONS = {
    "l": "left", "r": "right", "u": "up", "d": "down",
    "left": "left", "right": "right", "up": "up", "down": "down",
}


def _lua_str(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _lua_workspace(value):
    value = value.strip()
    if re.fullmatch(r"-?\d+", value):
        return value
    if re.fullmatch(r"e[+-]\d+", value):
        return _lua_str(value)
    if value.startswith(("special:", "name:")):
        return _lua_str(value)
    raise ValueError(
        "unsupported workspace `%s`; use a number, e+1/e-1, special:NAME or "
        "name:NAME" % value
    )


def _legacy_dispatch_to_lua(expr):
    """Map one legacy dispatcher expression to the Hyprland 0.57 Lua API."""
    try:
        parts = shlex.split(expr)
    except ValueError as exc:
        raise ValueError("could not parse the legacy dispatcher (%s)" % exc)
    if not parts:
        raise ValueError("Empty dispatch expression.")
    name, rest = parts[0], parts[1:]

    # `hyprctl dispatch workspace 3 && echo done` must not be read as workspace
    # "3 && echo done". Refuse anything that is really a compound shell command;
    # `exec` is the exception because its argument is itself a shell command.
    if name != "exec" and re.search(r"[;&|`]|\$\(", " ".join(rest)):
        raise ValueError(
            "the dispatch is part of a larger shell command; run the dispatch as "
            "its own command"
        )

    if name == "workspace":
        if not rest:
            raise ValueError("`workspace` needs a workspace argument.")
        return "hl.dsp.focus({workspace = %s})" % _lua_workspace(" ".join(rest))
    if name == "movetoworkspace":
        if not rest:
            raise ValueError("`movetoworkspace` needs a workspace argument.")
        return "hl.dsp.window.move({workspace = %s})" % _lua_workspace(" ".join(rest))
    if name in ("killactive", "closewindow"):
        return "hl.dsp.window.close()"
    if name == "fullscreen":
        arg = rest[0] if rest else "0"
        if arg == "0":
            return "hl.dsp.window.fullscreen()"
        if arg == "1":
            return 'hl.dsp.window.fullscreen({action = "toggle", mode = "maximized"})'
        raise ValueError("`fullscreen %s` is not a known legacy mode (use 0 or 1)." % arg)
    if name == "togglefloating":
        return 'hl.dsp.window.float({action = "toggle"})'
    if name == "pseudo":
        return "hl.dsp.window.pseudo()"
    if name in ("movewindow", "movefocus"):
        if not rest or rest[0] not in _LUA_DIRECTIONS:
            raise ValueError("`%s` needs a direction (l, r, u, d)." % name)
        direction = _LUA_DIRECTIONS[rest[0]]
        if name == "movewindow":
            return 'hl.dsp.window.move({direction = "%s"})' % direction
        return 'hl.dsp.focus({direction = "%s"})' % direction
    if name == "resizeactive":
        if len(rest) < 2 or not re.fullmatch(r"-?\d+", rest[0]) or not re.fullmatch(r"-?\d+", rest[1]):
            raise ValueError("`resizeactive` needs numeric x and y offsets.")
        return "hl.dsp.window.resize({x = %s, y = %s, relative = true})" % (rest[0], rest[1])
    if name == "exec":
        if not rest:
            raise ValueError("`exec` needs a command.")
        return "hl.dsp.exec_cmd(%s)" % _lua_str(" ".join(rest))
    if name == "togglespecialworkspace":
        special = rest[0] if rest else "special"
        return "hl.dsp.workspace.toggle_special(%s)" % _lua_str(special)
    if name == "togglesplit":
        return 'hl.dsp.layout("togglesplit")'
    if name == "global":
        if not rest:
            raise ValueError("`global` needs a name.")
        return "hl.dsp.global(%s)" % _lua_str(" ".join(rest))
    if name == "exit":
        return "hl.dsp.exit()"

    raise ValueError(
        "cannot map legacy dispatcher `%s` to the Hyprland 0.57 Lua API "
        "automatically" % name
    )


def normalize_hypr_dispatch(command):
    """Rewrite a legacy `hyprctl dispatch ...` command to the Lua form.

    Returns (command, note). The command is unchanged and note is empty when it
    is already Lua or not a Hyprland dispatch. Raises ValueError for a legacy
    dispatcher that cannot be mapped, so the caller refuses it before approval.
    """
    if "hyprctl" not in command:
        return command, ""

    match = re.match(
        r"^\s*(hyprctl(?:\s+(?:--instance\s+\S+|-\S+))*)\s+dispatch\s+(.+?)\s*$",
        command,
        re.S,
    )
    if not match:
        if re.search(
            r"\bhyprctl\s+(?:--instance\s+\S+\s+|-\S+\s+)*dispatch\b", command
        ):
            raise ValueError(
                "This shell command wraps a legacy `hyprctl dispatch` in a larger "
                "command. Run the dispatch as its own command with the Lua form, "
                "e.g. hyprctl dispatch 'hl.dsp.focus({workspace = 3})'."
            )
        return command, ""

    prefix, expr = match.group(1).strip(), match.group(2).strip()
    bare = expr
    if len(bare) >= 2 and bare[0] == bare[-1] and bare[0] in ("'", '"'):
        bare = bare[1:-1].strip()
    if bare.startswith(("hl.", "return ", "(")):
        return command, ""

    lua = _legacy_dispatch_to_lua(bare)
    return prefix + " dispatch " + shlex.quote(lua), "Rewrote legacy dispatcher to Lua: " + lua


TOOL_FUNCS = {
    "read_file": tool_read_file,
    "list_dir": tool_list_dir,
    "search_files": tool_search_files,
    "fetch_url": tool_fetch_url,
    "web_search": tool_web_search,
    "update_plan": tool_update_plan,
    "screenshot": tool_screenshot,
    "mouse_move": tool_mouse_move,
    "mouse_click": tool_mouse_click,
    "mouse_scroll": tool_mouse_scroll,
    "mouse_drag": tool_mouse_drag,
    "keyboard_type": tool_keyboard_type,
    "keyboard_key": tool_keyboard_key,
    "run_actions": tool_run_actions,
    "create_project": tool_create_project,
    "write_file": tool_write_file,
    "edit_file": tool_edit_file,
    "run_command": tool_run_command,
}


def run_tool(name, args):
    """Run a tool and return (ok, output, image).

    Most tools return a 2-tuple; screenshot adds an image dict that the agent
    loop attaches to the next model turn.
    """
    func = TOOL_FUNCS.get(name)
    if not func:
        return False, "Unknown tool: %s" % name, None
    if not isinstance(args, dict):
        args = {}
    try:
        result = func(args)
    except FileNotFoundError as exc:
        return False, "Not found: %s" % (exc.filename or exc), None
    except PermissionError as exc:
        return False, "Permission denied: %s" % (exc.filename or exc), None
    except IsADirectoryError:
        return False, "That path is a directory, not a file.", None
    except Exception as exc:  # noqa: BLE001
        return False, "%s: %s" % (type(exc).__name__, exc), None
    if isinstance(result, tuple) and len(result) == 3:
        return result
    if isinstance(result, tuple) and len(result) == 2:
        return result[0], result[1], None
    return False, "Tool returned an invalid result.", None


# ───────────────────────────── approvals ─────────────────────────────


def resolve_approval(call_id, approved):
    with _approval_lock:
        slot = _approvals.get(call_id)
    if not slot:
        return
    slot["approved"] = bool(approved)
    slot["event"].set()


def await_approval(request_id, call_id, name, args):
    """Ask the UI and block this request's thread until the user answers."""
    event = threading.Event()
    slot = {"event": event, "approved": False}
    with _approval_lock:
        _approvals[call_id] = slot
    send({
        "type": "approval",
        "id": request_id,
        "callId": call_id,
        "name": name,
        "args": args,
    })
    deadline = time.time() + APPROVAL_TIMEOUT
    while time.time() < deadline:
        if event.wait(0.25):
            break
        if is_cancelled(request_id):
            break
    with _approval_lock:
        _approvals.pop(call_id, None)
    return slot["approved"] and not is_cancelled(request_id)


# ───────────────────────────── interactive input ─────────────────────────────


def resolve_input(call_id, value, cancelled=False):
    with _input_lock:
        slot = _inputs.get(call_id)
    if not slot:
        return
    slot["value"] = value
    slot["cancelled"] = bool(cancelled)
    slot["event"].set()


def await_input(request_id, call_id, prompt, secret, command=""):
    """Ask the UI for the answer to a command's prompt.

    Returns (value, cancelled). The value is never logged and never included in
    the tool output; the caller scrubs it as a second line of defence.
    """
    event = threading.Event()
    slot = {"event": event, "value": "", "cancelled": False}
    with _input_lock:
        _inputs[call_id] = slot
    send({
        "type": "input",
        "id": request_id,
        "callId": call_id,
        "name": "run_command",
        "args": {"command": command},
        "prompt": prompt,
        "secret": bool(secret),
    })
    deadline = time.time() + INPUT_TIMEOUT
    while time.time() < deadline:
        if event.wait(0.25):
            break
        if is_cancelled(request_id):
            slot["cancelled"] = True
            break
    with _input_lock:
        _inputs.pop(call_id, None)
    if is_cancelled(request_id):
        return "", True
    if not event.is_set():
        return "", True
    return slot["value"], slot["cancelled"]


# ───────────────────────────── agent loop ─────────────────────────────


def openai_agent_turn(req, messages, system, features=None):
    base = req.get("baseUrl") or ""
    model = req.get("model") or ""
    key = req.get("apiKey") or ""
    wire = []
    if system:
        wire.append({"role": "system", "content": system})
    wire.extend(messages)

    payload = {
        "model": model,
        "messages": wire,
        "tools": openai_tools(features),
        "tool_choice": "auto",
    }
    temp = req.get("temperature")
    if temp is not None and not model.startswith(("o1", "o3", "o4")):
        payload["temperature"] = max(0.0, min(2.0, float(temp)))

    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
        "User-Agent": "hexinagent/1.0",
    }
    if key:
        headers["Authorization"] = "Bearer " + key
    headers["HTTP-Referer"] = "https://github.com/hexin"
    headers["X-Title"] = "HexinAgent"

    data = http_json(openai_url(base), headers, payload)
    choices = data.get("choices") or []
    if not choices:
        raise RuntimeError("The provider returned no choices.")
    msg = choices[0].get("message") or {}
    text, content_thinking = _read_content(msg.get("content"))
    if not text:
        text = choices[0].get("text") or ""
    thinking = _merge_thinking(
        msg.get("reasoning_content"),
        msg.get("reasoning"),
        msg.get("thinking"),
        msg.get("reasoning_details"),
        content_thinking,
    )
    calls = []
    for tc in msg.get("tool_calls") or []:
        fn = tc.get("function") or {}
        raw = fn.get("arguments") or "{}"
        try:
            args = json.loads(raw) if isinstance(raw, str) else raw
        except Exception:
            args = {}
        if not isinstance(args, dict):
            args = {}
        call = {
            "id": tc.get("id") or ("call_" + str(int(time.time() * 1000)) + str(len(calls))),
            "name": fn.get("name") or "",
            "args": args,
        }
        # Gemini 3 returns an opaque thought signature with every function call
        # and rejects the next turn if it is not sent back verbatim. Other
        # providers do not send extra_content, so this stays out of their wire
        # format.
        if tc.get("extra_content"):
            call["extra_content"] = tc["extra_content"]
        calls.append(call)
    # DeepSeek's thinking models require reasoning_content to be sent back on
    # the assistant message during a tool-call round-trip, and OpenRouter
    # expects reasoning_details in the same place. Only echo what this
    # provider actually returned.
    assistant_extra = {}
    reasoning_content = msg.get("reasoning_content")
    if isinstance(reasoning_content, str) and reasoning_content:
        assistant_extra["reasoning_content"] = reasoning_content
    reasoning_details = msg.get("reasoning_details")
    if isinstance(reasoning_details, list) and reasoning_details:
        assistant_extra["reasoning_details"] = reasoning_details
    return text, calls, thinking, assistant_extra


def anthropic_agent_turn(req, messages, system, features=None):
    base = req.get("baseUrl") or ""
    payload = {
        "model": req.get("model") or "",
        "max_tokens": 4096,
        "messages": messages,
        "tools": anthropic_tools(features),
    }
    if system:
        payload["system"] = system
    temp = req.get("temperature")
    if temp is not None:
        payload["temperature"] = max(0.0, min(1.0, float(temp)))

    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
        "anthropic-version": "2023-06-01",
        "User-Agent": "hexinagent/1.0",
    }
    key = req.get("apiKey") or ""
    if key:
        headers["x-api-key"] = key

    data = http_json(anthropic_url(base), headers, payload)
    blocks = data.get("content") or []
    text_parts = []
    reasoning_parts = []
    thinking_blocks = []
    calls = []
    for b in blocks:
        if not isinstance(b, dict):
            continue
        btype = b.get("type")
        if btype == "text":
            text_parts.append(b.get("text", ""))
        elif btype in ("thinking", "redacted_thinking"):
            thinking_blocks.append(b)
            if btype == "thinking":
                piece = b.get("thinking") or b.get("text") or ""
                if isinstance(piece, str) and piece.strip():
                    reasoning_parts.append(piece.strip())
        elif btype == "tool_use":
            args = b.get("input")
            calls.append({
                "id": b.get("id") or ("call_" + str(int(time.time() * 1000)) + str(len(calls))),
                "name": b.get("name") or "",
                "args": args if isinstance(args, dict) else {},
            })
    text, content_thinking = _read_content("".join(text_parts))
    thinking = _merge_thinking(reasoning_parts, content_thinking)
    return text, calls, thinking, thinking_blocks


def append_assistant(kind, messages, text, calls, thinking_blocks=None):
    if kind == "anthropic":
        blocks = []
        for block in thinking_blocks or []:
            if isinstance(block, dict):
                blocks.append(block)
        if text:
            blocks.append({"type": "text", "text": text})
        for call in calls:
            blocks.append({
                "type": "tool_use",
                "id": call["id"],
                "name": call["name"],
                "input": call["args"],
            })
        messages.append({"role": "assistant", "content": blocks})
    else:
        wire_calls = []
        for call in calls:
            entry = {
                "id": call["id"],
                "type": "function",
                "function": {
                    "name": call["name"],
                    "arguments": json.dumps(call["args"], ensure_ascii=False),
                },
            }
            if call.get("extra_content"):
                entry["extra_content"] = call["extra_content"]
            wire_calls.append(entry)
        assistant = {
            "role": "assistant",
            "content": text or None,
            "tool_calls": wire_calls,
        }
        if isinstance(thinking_blocks, dict):
            for key in ("reasoning_content", "reasoning_details"):
                if thinking_blocks.get(key):
                    assistant[key] = thinking_blocks[key]
        messages.append(assistant)


def append_tool_results(kind, messages, results):
    if kind == "anthropic":
        blocks = []
        for call, ok, output, image in results:
            content = [{"type": "text", "text": output}]
            if image:
                content.append({
                    "type": "image",
                    "source": {
                        "type": "base64",
                        "media_type": image["media"],
                        "data": image["data"],
                    },
                })
            blocks.append({
                "type": "tool_result",
                "tool_use_id": call["id"],
                "content": content,
                "is_error": not ok,
            })
        messages.append({"role": "user", "content": blocks})
    else:
        images = []
        for call, _ok, output, image in results:
            messages.append({
                "role": "tool",
                "tool_call_id": call["id"],
                "content": output,
            })
            if image:
                images.append(image)
        if images:
            # OpenAI-compatible providers take images on user messages. Keep
            # every tool message contiguous, then add the images in one user
            # turn: interleaving a user message between tool results is invalid.
            content = [{"type": "text", "text": "Screenshot from the tool call above:"}]
            for image in images:
                content.append({
                    "type": "image_url",
                    "image_url": {
                        "url": "data:%s;base64,%s" % (image["media"], image["data"]),
                    },
                })
            messages.append({"role": "user", "content": content})


# The provider call is not streamed, so the whole answer lands at once. Reveal
# it as `delta` events anyway: the bubble fills in smoothly and the neon frame
# switches from the "thinking" wave to the "responding" pulses while the text
# is arriving. Short and long answers both take roughly the same time.
STREAM_MIN_SECONDS = 1.2
STREAM_MAX_SECONDS = 2.8
STREAM_CHARS_PER_SECOND = 900.0


def _stream_events(request_id, text, event, min_seconds, max_seconds,
                   chars_per_second, min_steps, max_steps):
    text = text or ""
    if not text:
        return True
    steps = max(min_steps, min(max_steps, len(text) // 8))
    duration = min(
        max_seconds,
        max(min_seconds, len(text) / chars_per_second),
    )
    delay = duration / steps
    size = max(1, -(-len(text) // steps))  # ceil division
    for start in range(0, len(text), size):
        if is_cancelled(request_id):
            return False
        if not send({
            "type": event,
            "id": request_id,
            "text": text[start:start + size],
        }):
            return True
        time.sleep(delay)
    return True


def send_text_stream(request_id, text):
    """Send `text` as a run of delta events, then let the caller send `done`.

    Returns False if the request was cancelled mid-reveal. A failed write means
    the UI is gone; the caller's `done` still carries the full text, so it is
    safe to continue.
    """
    return _stream_events(
        request_id, text, "delta",
        STREAM_MIN_SECONDS, STREAM_MAX_SECONDS, STREAM_CHARS_PER_SECOND, 12, 90,
    )


def send_thinking_stream(request_id, text):
    """Reveal provider reasoning as `thinking` events on the pending bubble."""
    return _stream_events(request_id, text, "thinking", 0.25, 1.3, 2200.0, 4, 60)


def _send_tool_refusal(request_id, call, args, reason):
    send({
        "type": "tool",
        "id": request_id,
        "callId": call["id"],
        "name": call["name"],
        "args": args,
        "output": reason,
        "ok": False,
    })


def _emit_agent_metrics(request_id, metrics, task_start):
    """Send and persist the timing summary for one agent request."""
    fastact_sum = metrics.get("fastact") or {}
    summary = {
        "type": "metrics",
        "id": request_id,
        "aiInferenceMs": round(metrics.get("aiInferenceMs", 0.0), 3),
        "aiSteps": int(metrics.get("aiSteps", 0)),
        "toolMs": round(metrics.get("toolMs", 0.0), 3),
        "screenshotMs": round(metrics.get("screenshotMs", 0.0), 3),
        "fastact": {
            "batches": int(fastact_sum.get("batches", 0)),
            "actions": int(fastact_sum.get("actions", 0)),
            "dispatchMs": round(fastact_sum.get("dispatchMs", 0.0), 3),
            "inputMs": round(fastact_sum.get("inputMs", 0.0), 3),
            "screenshotMs": round(fastact_sum.get("screenshotMs", 0.0), 3),
            "totalMs": round(fastact_sum.get("totalMs", 0.0), 3),
        },
        "totalTaskMs": round((time.monotonic() - task_start) * 1000.0, 3),
    }
    send(summary)
    try:
        state_home = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
        log_dir = os.path.join(state_home, "hexin")
        os.makedirs(log_dir, exist_ok=True)
        with open(os.path.join(log_dir, "agent-metrics.jsonl"), "a") as handle:
            handle.write(json.dumps(summary, ensure_ascii=False) + "\n")
    except OSError:
        pass


def handle_agent(req):
    request_id = req.get("id") or ""
    kind = "anthropic" if req.get("kind") == "anthropic" else "openai"
    system = req.get("systemPrompt") or ""
    # Settings > HexinAgent policy. Missing keys default to on so an older UI
    # build keeps working.
    if req.get("enabled") is False:
        send({
            "type": "error",
            "id": request_id,
            "message": "HexinAgent is turned off in Settings > HexinAgent.",
        })
        return
    features = req.get("features")
    if not isinstance(features, dict):
        features = {}
    approvals = req.get("approvals")
    if not isinstance(approvals, dict):
        approvals = {}
    try:
        messages = prepare_messages(kind, req.get("messages") or [])
    except Exception as exc:  # noqa: BLE001
        send({"type": "error", "id": request_id, "message": str(exc)})
        return
    # Content hashes this request has already produced per file. If a later edit
    # would reproduce one, the model is undoing and redoing the same change;
    # refuse it before it reaches an approval card.
    seen_states = {}
    task_start = time.monotonic()
    metrics = {
        "aiInferenceMs": 0.0,
        "aiSteps": 0,
        "toolMs": 0.0,
        "screenshotMs": 0.0,
        "fastact": {
            "batches": 0,
            "actions": 0,
            "dispatchMs": 0.0,
            "inputMs": 0.0,
            "screenshotMs": 0.0,
            "totalMs": 0.0,
        },
    }
    metrics_sent = False
    try:
        reasoning_sent = False
        for _step in range(MAX_AGENT_STEPS):
            if is_cancelled(request_id):
                return
            turn_start = time.monotonic()
            if kind == "anthropic":
                text, calls, thinking, thinking_blocks = anthropic_agent_turn(
                    req, messages, system, features
                )
            else:
                text, calls, thinking, thinking_blocks = openai_agent_turn(
                    req, messages, system, features
                )
            metrics["aiInferenceMs"] += (time.monotonic() - turn_start) * 1000.0
            metrics["aiSteps"] += 1

            if thinking:
                piece = thinking if not reasoning_sent else "\n\n" + thinking
                reasoning_sent = True
                if not send_thinking_stream(request_id, piece):
                    return

            if not calls:
                if is_cancelled(request_id):
                    return
                final_text = text or "(empty response)"
                if not send_text_stream(request_id, final_text):
                    return
                if is_cancelled(request_id):
                    return
                _emit_agent_metrics(request_id, metrics, task_start)
                metrics_sent = True
                send({"type": "done", "id": request_id, "text": final_text})
                return

            append_assistant(kind, messages, text, calls, thinking_blocks)

            results = []
            for call in calls:
                if is_cancelled(request_id):
                    return
                name = call["name"]
                args = call["args"]
                dispatch_note = ""
                path = None
                new_hash = None

                if not tool_enabled(name, features):
                    feature = FEATURE_TOOLS.get(name, "")
                    label = FEATURE_LABELS.get(feature, feature or name)
                    reason = (
                        "Refused: %s is turned off in Settings > HexinAgent. "
                        "Tell the user to enable it there if they want this action."
                        % label
                    )
                    _send_tool_refusal(request_id, call, args, reason)
                    results.append((call, False, reason, None))
                    continue

                if name == "update_plan":
                    # Planning is UI/progress state only: validate, stream the
                    # new list to the card, and feed a compact summary back to
                    # the model. It never touches files or asks for approval.
                    try:
                        steps = normalize_plan_steps(args)
                    except ValueError as exc:
                        ok, output = False, str(exc)
                    else:
                        ok, output = True, format_plan_output(steps)
                        send({
                            "type": "plan",
                            "id": request_id,
                            "callId": call["id"],
                            "steps": steps,
                        })
                    results.append((call, ok, output, None))
                    continue

                if name == "run_command":
                    if features.get("packages", True) is False:
                        pm = package_change_in(args.get("command") or "")
                        if pm:
                            reason = (
                                "Refused: package management is turned off in "
                                "Settings > HexinAgent, so `%s` may not install, "
                                "remove or upgrade packages. Read-only queries and "
                                "other commands still work." % pm
                            )
                            _send_tool_refusal(request_id, call, args, reason)
                            results.append((call, False, reason, None))
                            continue
                    try:
                        new_command, dispatch_note = normalize_hypr_dispatch(
                            args.get("command") or ""
                        )
                    except ValueError as exc:
                        reason = "Refused: %s. Use the Lua dispatcher form, e.g. " \
                                 "hyprctl dispatch 'hl.dsp.focus({workspace = 3})'." % exc
                        _send_tool_refusal(request_id, call, args, reason)
                        results.append((call, False, reason, None))
                        continue
                    if new_command != args.get("command"):
                        args = dict(args)
                        args["command"] = new_command
                        call["args"] = args
                    try:
                        cwd = resolve_cwd(args.get("cwd"))
                    except ValueError as exc:
                        reason = "Refused: %s." % exc
                        _send_tool_refusal(request_id, call, args, reason)
                        results.append((call, False, reason, None))
                        continue
                    if cwd and cwd != args.get("cwd"):
                        args = dict(args)
                        args["cwd"] = cwd
                        call["args"] = args
                elif name == "run_actions":
                    ok_val, val_error, normalized = validate_run_actions(args)
                    if not ok_val:
                        reason = "Refused: " + val_error
                        _send_tool_refusal(request_id, call, args, reason)
                        results.append((call, False, reason, None))
                        continue
                    args = dict(args)
                    args["actions"] = normalized["actions"]
                    args["timeout"] = normalized["timeout"]
                    call["args"] = args
                elif name in ("write_file", "edit_file", "create_project"):
                    ok_pre, reason, path, new_hash = preflight_change(name, args)
                    if not ok_pre:
                        _send_tool_refusal(request_id, call, args, reason)
                        results.append((call, False, reason, None))
                        continue
                    if path and new_hash and new_hash in seen_states.get(path, set()):
                        reason = (
                            "Refused: this edit would return %s to a state it already "
                            "had earlier in this request. You are undoing and redoing "
                            "the same change. Re-read the file, decide the final "
                            "content, then make one edit." % path
                        )
                        _send_tool_refusal(request_id, call, args, reason)
                        results.append((call, False, reason, None))
                        continue

                needs_approval = approval_required(name, approvals)
                if name == "run_actions" and not needs_approval:
                    # Sensitive steps always ask, even when the input approval
                    # switch is off (the default).
                    needs_approval = run_actions_sensitive(args.get("actions"))
                if needs_approval:
                    approved = await_approval(request_id, call["id"], name, args)
                    if is_cancelled(request_id):
                        return
                    if not approved:
                        send({
                            "type": "tool",
                            "id": request_id,
                            "callId": call["id"],
                            "name": name,
                            "args": args,
                            "output": "The user denied this action.",
                            "ok": False,
                            "denied": True,
                        })
                        results.append((
                            call,
                            False,
                            "Denied by the user. Do not retry it. Explain what you would "
                            "have done, or ask how they want to proceed.",
                            None,
                        ))
                        continue

                send({
                    "type": "tool",
                    "id": request_id,
                    "callId": call["id"],
                    "name": name,
                    "args": args,
                    "pending": True,
                })
                # exec_command() reads this to attach an interactive prompt to
                # the right request and card.
                _tool_ctx.request_id = request_id
                _tool_ctx.call_id = call["id"]
                _tool_ctx.screenshot_ms = 0.0
                _tool_ctx.fastact_metrics = []
                tool_start = time.monotonic()
                ok, output, image = run_tool(name, args)
                metrics["toolMs"] += (time.monotonic() - tool_start) * 1000.0
                metrics["screenshotMs"] += float(getattr(_tool_ctx, "screenshot_ms", 0.0) or 0.0)
                for entry in getattr(_tool_ctx, "fastact_metrics", []) or []:
                    if not isinstance(entry, dict):
                        continue
                    agg = metrics["fastact"]
                    agg["batches"] += int(entry.get("batches", 0))
                    agg["actions"] += int(entry.get("actions", 0))
                    agg["dispatchMs"] += float(entry.get("dispatchMs", 0.0) or 0.0)
                    agg["inputMs"] += float(entry.get("inputMs", 0.0) or 0.0)
                    agg["screenshotMs"] += float(entry.get("screenshotMs", 0.0) or 0.0)
                    agg["totalMs"] += float(entry.get("totalMs", 0.0) or 0.0)
                if dispatch_note:
                    output = dispatch_note + "\n" + output
                if ok and path and new_hash:
                    seen_states.setdefault(path, set()).add(new_hash)
                send({
                    "type": "tool",
                    "id": request_id,
                    "callId": call["id"],
                    "name": name,
                    "args": args,
                    "output": output,
                    "ok": ok,
                    "imagePath": image["path"] if image else "",
                })
                results.append((call, ok, output, image))

            if is_cancelled(request_id):
                return
            append_tool_results(kind, messages, results)

        _emit_agent_metrics(request_id, metrics, task_start)
        metrics_sent = True
        send({
            "type": "done",
            "id": request_id,
            "text": "Stopped after %d tool steps. Ask me to continue if you want me to keep going."
                    % MAX_AGENT_STEPS,
        })
    except Exception as exc:  # noqa: BLE001
        if is_cancelled(request_id):
            return
        _emit_agent_metrics(request_id, metrics, task_start)
        metrics_sent = True
        send({"type": "error", "id": request_id, "message": str(exc)})
    finally:
        if not metrics_sent:
            _emit_agent_metrics(request_id, metrics, task_start)
        release_held_keys(request_id)
        clear_cancelled(request_id)


# ───────────────────────────── legacy ─────────────────────────────


def handle_legacy(line):
    cmd = line.strip()
    if not cmd:
        return
    first = cmd.split()[0] if cmd.split() else ""
    if first in REVIEW_COMMANDS:
        send({
            "type": "proposal",
            "title": "Action Proposal",
            "message": "Review this command before approving:",
            "code": cmd,
        })
    else:
        send({"type": "note", "title": "HexinAgent", "message": "Received: " + cmd})


def dispatch(line):
    line = line.strip()
    if not line:
        return
    try:
        req = json.loads(line)
    except Exception:
        handle_legacy(line)
        return
    if not isinstance(req, dict):
        return

    kind = req.get("type")
    if kind == "chat":
        threading.Thread(target=handle_chat, args=(req,), daemon=True).start()
    elif kind == "agent":
        threading.Thread(target=handle_agent, args=(req,), daemon=True).start()
    elif kind == "approve":
        resolve_approval(req.get("callId") or "", req.get("approved") is True)
    elif kind == "input-result":
        resolve_input(
            req.get("callId") or "",
            req.get("value") or "",
            req.get("cancelled") is True,
        )
    elif kind == "run":
        threading.Thread(target=handle_run, args=(req,), daemon=True).start()
    elif kind == "stop":
        mark_cancelled(req.get("id") or "")
    elif kind == "ping":
        send({"type": "ready"})
    elif kind:
        send({"type": "note", "title": "HexinAgent", "message": "Unknown request: " + str(kind)})
    else:
        handle_legacy(line)


# ───────────────────────────── main ─────────────────────────────


def evict_other_daemons():
    """Only one daemon may read the input FIFO; later ones take over."""
    import signal

    me = os.getpid()
    for entry in os.listdir("/proc"):
        if not entry.isdigit() or int(entry) == me:
            continue
        pid = int(entry)
        try:
            with open("/proc/%d/cmdline" % pid, "rb") as f:
                argv = f.read().split(b"\0")
        except OSError:
            continue
        if not argv or not argv[0]:
            continue
        exe = os.path.basename(argv[0].decode("utf-8", "replace"))
        if "python" not in exe:
            continue
        script = [a.decode("utf-8", "replace") for a in argv[1:3] if a]
        if any(os.path.basename(s) == "hexinagentd.py" for s in script):
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass


def open_input():
    """Open the request FIFO for reading.

    A blocking open() is the whole point: it parks the daemon in the kernel
    until Quickshell (or any other writer) connects, instead of polling a
    reader that has no writer. A FIFO opened O_RDONLY|O_NONBLOCK with no
    writer is *permanently* readable and read() returns b"" — that is the EOF
    busy-loop that used to burn a core.
    """
    return os.open(IPC_OUT, os.O_RDONLY)


def read_pipe():
    """Block on the request FIFO, dispatching every complete line.

    Returns when the writer closes its end (read() gives EOF), so the caller
    can reopen. Data already written is drained before EOF is seen, because
    read() hands back the buffered bytes first and only then reports b"".
    """
    fd = open_input()
    buf = b""
    try:
        while True:
            try:
                chunk = os.read(fd, 4096)
            except InterruptedError:
                continue
            except OSError as exc:  # noqa: BLE001
                sys.stderr.write("hexinagentd: read error: %s\n" % exc)
                return

            if not chunk:
                # Every writer closed. A trailing line without a newline is
                # dropped: the protocol always terminates a request with one.
                if buf.strip():
                    sys.stderr.write("hexinagentd: discarding a partial request\n")
                return

            buf += chunk
            while b"\n" in buf:
                raw, buf = buf.split(b"\n", 1)
                try:
                    dispatch(raw.decode("utf-8", "replace"))
                except Exception as exc:  # noqa: BLE001
                    sys.stderr.write("hexinagentd: dispatch error: %s\n" % exc)
                    sys.stderr.flush()
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


def main():
    ensure_fifos()
    evict_other_daemons()

    sys.stderr.write("hexinagentd: listening\n")
    sys.stderr.flush()
    send({"type": "ready"})

    while True:
        try:
            # Blocks here until a writer connects, then until it writes.
            read_pipe()
        except InterruptedError:
            continue
        except OSError as exc:  # noqa: BLE001
            # The FIFO is gone (tmp cleaner, manual rm) — put it back.
            sys.stderr.write("hexinagentd: cannot open input fifo: %s\n" % exc)
            ensure_fifos()

        # The writer went away, or the open failed. Never spin: a closed or
        # missing FIFO would otherwise be "readable" forever and eat a core.
        time.sleep(0.01)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
