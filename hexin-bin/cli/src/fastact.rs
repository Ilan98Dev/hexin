//! FastAct: local batch desktop automation engine for HexinAgent.
//!
//! The AI produces a validated sequence of input actions (`run_actions`). The
//! Python agent daemon checks permissions and approvals, then sends the whole
//! sequence to this persistent Rust service over a Unix socket. The service
//! executes the sequence locally without asking the model between actions,
//! reuses the existing ydotoold input backend by writing `input_event` structs
//! straight to ydotoold's datagram socket (no `ydotool` process per action),
//! supports cancellation and timeouts, captures screenshots only at explicit
//! verification points, and reports structured timings.
//!
//! Commands (under `hexin agent fastact`):
//!   serve             run the persistent automation service (foreground)
//!   run ACTIONS_JSON  send one batch to the service and print its result
//!   status            ping the service
//!   cancel ID         cancel a running batch

use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixDatagram, UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use clap::Subcommand;
use crate::util::Result as HexinResult;

pub const MAX_ACTIONS: usize = 50;
pub const MAX_TEXT: usize = 8000;
pub const DEFAULT_TIMEOUT: f64 = 15.0;
pub const MAX_TIMEOUT: f64 = 120.0;

const STOP_CANCELLED: &str = "__fastact_cancelled__";
const STOP_TIMEOUT: &str = "__fastact_timeout__";

// ───────────────────────────── action schema ─────────────────────────────

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MouseButton {
    Left,
    Right,
    Middle,
}

impl MouseButton {
    fn parse(value: Option<&Value>) -> Result<Self, String> {
        match value {
            None | Some(Value::Null) => Ok(Self::Left),
            Some(Value::String(text)) => match text.trim().to_ascii_lowercase().as_str() {
                "left" => Ok(Self::Left),
                "right" => Ok(Self::Right),
                "middle" => Ok(Self::Middle),
                _ => Err("button must be left, right or middle".into()),
            },
            Some(_) => Err("button must be left, right or middle".into()),
        }
    }

    fn key_code(self) -> u16 {
        match self {
            Self::Left => 0x110,
            Self::Right => 0x111,
            Self::Middle => 0x112,
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::Left => "left",
            Self::Right => "right",
            Self::Middle => "middle",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyMode {
    Tap,
    Down,
    Up,
}

impl KeyMode {
    fn parse(value: Option<&Value>) -> Result<Self, String> {
        match value {
            None | Some(Value::Null) => Ok(Self::Tap),
            Some(Value::String(text)) => match text.trim().to_ascii_lowercase().as_str() {
                "tap" | "press" | "click" => Ok(Self::Tap),
                "down" => Ok(Self::Down),
                "up" => Ok(Self::Up),
                _ => Err("mode must be tap, down or up".into()),
            },
            Some(_) => Err("mode must be tap, down or up".into()),
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::Tap => "tap",
            Self::Down => "down",
            Self::Up => "up",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Expect {
    Changed,
    Same,
}

impl Expect {
    fn parse(value: Option<&Value>) -> Result<Option<Self>, String> {
        match value {
            None | Some(Value::Null) => Ok(None),
            Some(Value::String(text)) => match text.trim().to_ascii_lowercase().as_str() {
                "changed" => Ok(Some(Self::Changed)),
                "same" => Ok(Some(Self::Same)),
                _ => Err("expect must be `changed` or `same`".into()),
            },
            Some(_) => Err("expect must be `changed` or `same`".into()),
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::Changed => "changed",
            Self::Same => "same",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    Move {
        x: i32,
        y: i32,
    },
    Click {
        x: Option<i32>,
        y: Option<i32>,
        button: MouseButton,
        count: u32,
    },
    Scroll {
        direction: String,
        dx: i32,
        dy: i32,
    },
    Drag {
        from: Option<(i32, i32)>,
        to: (i32, i32),
        button: MouseButton,
        duration: f64,
    },
    Type {
        text: String,
    },
    Key {
        label: String,
        codes: Vec<u16>,
        mode: KeyMode,
        repeat: u32,
    },
    Wait {
        seconds: f64,
    },
    Screenshot {
        region: Option<String>,
        monitor: Option<String>,
        expect: Option<Expect>,
    },
}

impl Action {
    pub fn label(&self) -> &'static str {
        match self {
            Self::Move { .. } => "move",
            Self::Click { .. } => "click",
            Self::Scroll { .. } => "scroll",
            Self::Drag { .. } => "drag",
            Self::Type { .. } => "type",
            Self::Key { .. } => "key",
            Self::Wait { .. } => "wait",
            Self::Screenshot { .. } => "screenshot",
        }
    }
}

/// Validate and normalize a `run_actions` argument object.
/// Returns the parsed actions and the batch timeout in seconds.
pub fn parse_sequence(args: &Value) -> Result<(Vec<Action>, f64), String> {
    let obj = args
        .as_object()
        .ok_or_else(|| "run_actions arguments must be an object".to_string())?;
    for key in obj.keys() {
        if key != "actions" && key != "timeout" {
            return Err(format!("unsupported field `{key}` in run_actions"));
        }
    }
    let raw_actions = obj
        .get("actions")
        .and_then(Value::as_array)
        .ok_or_else(|| "actions must be a non-empty list".to_string())?;
    if raw_actions.is_empty() {
        return Err("actions must be a non-empty list".into());
    }
    if raw_actions.len() > MAX_ACTIONS {
        return Err(format!("too many actions (max {MAX_ACTIONS})"));
    }
    let timeout = match obj.get("timeout") {
        None | Some(Value::Null) => DEFAULT_TIMEOUT,
        Some(value) => {
            let seconds = value
                .as_f64()
                .ok_or_else(|| "timeout must be a number of seconds".to_string())?;
            if !(0.1..=MAX_TIMEOUT).contains(&seconds) {
                return Err(format!("timeout must be between 0.1 and {MAX_TIMEOUT} seconds"));
            }
            seconds
        }
    };

    let mut actions = Vec::with_capacity(raw_actions.len());
    for (index, step) in raw_actions.iter().enumerate() {
        actions.push(parse_step(step).map_err(|err| format!("action {}: {err}", index + 1))?);
    }
    Ok((actions, timeout))
}

fn step_object<'a>(
    step: &'a Value,
) -> Result<&'a serde_json::Map<String, Value>, String> {
    step.as_object()
        .ok_or_else(|| "each action must be an object".to_string())
}

fn check_fields(
    obj: &serde_json::Map<String, Value>,
    allowed: &[&str],
) -> Result<(), String> {
    for key in obj.keys() {
        if key != "action" && key != "sensitive" && !allowed.contains(&key.as_str()) {
            return Err(format!("unsupported field `{key}`"));
        }
    }
    Ok(())
}

fn coord(obj: &serde_json::Map<String, Value>, key: &str) -> Result<i32, String> {
    let value = obj
        .get(key)
        .ok_or_else(|| format!("{key} is required"))?;
    coord_value(value, key)
}

fn coord_value(value: &Value, key: &str) -> Result<i32, String> {
    let number = value
        .as_i64()
        .ok_or_else(|| format!("{key} must be an integer"))?;
    if !(0..=100_000).contains(&number) {
        return Err(format!("{key} is out of range"));
    }
    Ok(number as i32)
}

fn optional_coord(
    obj: &serde_json::Map<String, Value>,
    key: &str,
) -> Result<Option<i32>, String> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => coord_value(value, key).map(Some),
    }
}

fn parse_step(step: &Value) -> Result<Action, String> {
    let obj = step_object(step)?;
    let kind = obj
        .get("action")
        .and_then(Value::as_str)
        .ok_or_else(|| "action is required and must be a string".to_string())?
        .trim()
        .to_ascii_lowercase();
    if let Some(value) = obj.get("sensitive") {
        if !value.is_boolean() {
            return Err("sensitive must be true or false".into());
        }
    }
    match kind.as_str() {
        "move" => {
            check_fields(obj, &["x", "y"])?;
            Ok(Action::Move {
                x: coord(obj, "x")?,
                y: coord(obj, "y")?,
            })
        }
        "click" => {
            check_fields(obj, &["x", "y", "button", "count"])?;
            let x = optional_coord(obj, "x")?;
            let y = optional_coord(obj, "y")?;
            if x.is_some() != y.is_some() {
                return Err("give both x and y, or neither".into());
            }
            let button = MouseButton::parse(obj.get("button"))?;
            let count = match obj.get("count") {
                None | Some(Value::Null) => 1,
                Some(value) => {
                    let n = value
                        .as_i64()
                        .ok_or_else(|| "count must be an integer".to_string())?;
                    if !(1..=5).contains(&n) {
                        return Err("count must be an integer between 1 and 5".into());
                    }
                    n as u32
                }
            };
            Ok(Action::Click {
                x,
                y,
                button,
                count,
            })
        }
        "scroll" => {
            check_fields(obj, &["direction", "amount"])?;
            let direction = match obj.get("direction") {
                None | Some(Value::Null) => "down".to_string(),
                Some(Value::String(text)) => {
                    let low = text.trim().to_ascii_lowercase();
                    if !matches!(low.as_str(), "up" | "down" | "left" | "right") {
                        return Err("direction must be up, down, left or right".into());
                    }
                    low
                }
                Some(_) => return Err("direction must be up, down, left or right".into()),
            };
            let amount = match obj.get("amount") {
                None | Some(Value::Null) => 3,
                Some(value) => {
                    let n = value
                        .as_i64()
                        .ok_or_else(|| "amount must be an integer".to_string())?;
                    if !(1..=50).contains(&n) {
                        return Err("amount must be an integer between 1 and 50".into());
                    }
                    n as i32
                }
            };
            let (dx, dy) = match direction.as_str() {
                "up" => (0, amount),
                "down" => (0, -amount),
                "right" => (amount, 0),
                _ => (-amount, 0),
            };
            Ok(Action::Scroll { direction, dx, dy })
        }
        "drag" => {
            check_fields(
                obj,
                &["from_x", "from_y", "to_x", "to_y", "button", "duration"],
            )?;
            let to_x = coord(obj, "to_x")?;
            let to_y = coord(obj, "to_y")?;
            let from_x = optional_coord(obj, "from_x")?;
            let from_y = optional_coord(obj, "from_y")?;
            if from_x.is_some() != from_y.is_some() {
                return Err("give both from_x and from_y, or neither".into());
            }
            let from = match (from_x, from_y) {
                (Some(x), Some(y)) => Some((x, y)),
                _ => None,
            };
            let button = MouseButton::parse(obj.get("button"))?;
            let duration = match obj.get("duration") {
                None | Some(Value::Null) => 0.35,
                Some(value) => {
                    let seconds = value
                        .as_f64()
                        .ok_or_else(|| "duration must be a number of seconds".to_string())?;
                    if !(0.05..=3.0).contains(&seconds) {
                        return Err("duration must be between 0.05 and 3 seconds".into());
                    }
                    seconds
                }
            };
            Ok(Action::Drag {
                from,
                to: (to_x, to_y),
                button,
                duration,
            })
        }
        "type" => {
            check_fields(obj, &["text"])?;
            let text = obj
                .get("text")
                .and_then(Value::as_str)
                .ok_or_else(|| "text is required and must be a string".to_string())?;
            if text.is_empty() {
                return Err("text is required".into());
            }
            if text.chars().count() > MAX_TEXT {
                return Err(format!("text is too long (max {MAX_TEXT} characters)"));
            }
            for ch in text.chars() {
                if char_to_key(ch).is_none() {
                    return Err(format!("unsupported character `{ch}` in text"));
                }
            }
            Ok(Action::Type {
                text: text.to_string(),
            })
        }
        "key" => {
            check_fields(obj, &["keys", "key", "mode", "repeat"])?;
            let raw = match (obj.get("keys"), obj.get("key")) {
                (Some(Value::String(text)), _) => text.clone(),
                (Some(Value::Array(items)), _) => items
                    .iter()
                    .map(|item| {
                        item.as_str()
                            .map(|s| s.to_string())
                            .unwrap_or_else(|| item.to_string())
                    })
                    .collect::<Vec<_>>()
                    .join("+"),
                (None, Some(Value::String(text))) => text.clone(),
                _ => return Err("keys is required".into()),
            };
            let codes = parse_key_combo(&raw)?;
            let mode = KeyMode::parse(obj.get("mode"))?;
            let repeat = match obj.get("repeat") {
                None | Some(Value::Null) => 1,
                Some(value) => {
                    let n = value
                        .as_i64()
                        .ok_or_else(|| "repeat must be an integer".to_string())?;
                    if !(1..=20).contains(&n) {
                        return Err("repeat must be an integer between 1 and 20".into());
                    }
                    n as u32
                }
            };
            if mode != KeyMode::Tap && repeat != 1 {
                return Err("repeat can only be used with mode tap".into());
            }
            if mode == KeyMode::Up {
                // Release in reverse order, like keyboard_key.
                let mut reversed = codes;
                reversed.reverse();
                return Ok(Action::Key {
                    label: raw.trim().to_string(),
                    codes: reversed,
                    mode,
                    repeat,
                });
            }
            Ok(Action::Key {
                label: raw.trim().to_string(),
                codes,
                mode,
                repeat,
            })
        }
        "wait" => {
            check_fields(obj, &["seconds"])?;
            let seconds = match obj.get("seconds") {
                None | Some(Value::Null) => 0.5,
                Some(value) => {
                    let seconds = value
                        .as_f64()
                        .ok_or_else(|| "seconds must be a number".to_string())?;
                    if !(0.0..=30.0).contains(&seconds) {
                        return Err("seconds must be between 0 and 30".into());
                    }
                    seconds
                }
            };
            Ok(Action::Wait { seconds })
        }
        "screenshot" => {
            check_fields(obj, &["region", "monitor", "expect"])?;
            let region = match obj.get("region") {
                None | Some(Value::Null) => None,
                Some(Value::String(text)) => {
                    let text = text.trim().to_string();
                    if !valid_region(&text) {
                        return Err("region must look like `100,100 800x600`".into());
                    }
                    Some(text)
                }
                Some(_) => return Err("region must be a string".into()),
            };
            let monitor = match obj.get("monitor") {
                None | Some(Value::Null) => None,
                Some(Value::String(text)) => {
                    let text = text.trim().to_string();
                    if !valid_monitor(&text) {
                        return Err("monitor contains invalid characters".into());
                    }
                    Some(text)
                }
                Some(_) => return Err("monitor must be a string".into()),
            };
            let expect = Expect::parse(obj.get("expect"))?;
            Ok(Action::Screenshot {
                region,
                monitor,
                expect,
            })
        }
        _ => Err(format!(
            "unsupported action `{kind}` (use move, click, scroll, drag, type, key, wait or screenshot)"
        )),
    }
}

fn valid_region(text: &str) -> bool {
    let mut parts = text.split_whitespace();
    let Some(origin) = parts.next() else {
        return false;
    };
    let Some(size) = parts.next() else {
        return false;
    };
    if parts.next().is_some() {
        return false;
    }
    let origin_ok = match origin.split_once(',') {
        Some((x, y)) => {
            !x.is_empty()
                && !y.is_empty()
                && x.chars().all(|c| c.is_ascii_digit())
                && y.chars().all(|c| c.is_ascii_digit())
        }
        None => false,
    };
    let size_ok = match size.split_once('x') {
        Some((w, h)) => {
            !w.is_empty()
                && !h.is_empty()
                && w.chars().all(|c| c.is_ascii_digit())
                && h.chars().all(|c| c.is_ascii_digit())
        }
        None => false,
    };
    origin_ok && size_ok
}

fn valid_monitor(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= 64
        && text
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | ':' | '-'))
}

// ───────────────────────────── key map ─────────────────────────────

fn key_code(name: &str) -> Option<u16> {
    Some(match name {
        "esc" | "escape" => 1,
        "1" => 2,
        "2" => 3,
        "3" => 4,
        "4" => 5,
        "5" => 6,
        "6" => 7,
        "7" => 8,
        "8" => 9,
        "9" => 10,
        "0" => 11,
        "minus" | "-" => 12,
        "equal" | "=" => 13,
        "backspace" => 14,
        "tab" => 15,
        "q" => 16,
        "w" => 17,
        "e" => 18,
        "r" => 19,
        "t" => 20,
        "y" => 21,
        "u" => 22,
        "i" => 23,
        "o" => 24,
        "p" => 25,
        "leftbrace" | "[" | "leftbracket" => 26,
        "rightbrace" | "]" | "rightbracket" => 27,
        "enter" | "return" => 28,
        "leftctrl" | "leftcontrol" => 29,
        "a" => 30,
        "s" => 31,
        "d" => 32,
        "f" => 33,
        "g" => 34,
        "h" => 35,
        "j" => 36,
        "k" => 37,
        "l" => 38,
        "semicolon" | ";" => 39,
        "apostrophe" | "'" | "quote" => 40,
        "grave" | "`" | "backtick" => 41,
        "leftshift" | "shift" => 42,
        "backslash" | "\\" => 43,
        "z" => 44,
        "x" => 45,
        "c" => 46,
        "v" => 47,
        "b" => 48,
        "n" => 49,
        "m" => 50,
        "comma" | "," => 51,
        "dot" | "." | "period" => 52,
        "slash" | "/" => 53,
        "rightshift" => 54,
        "kpasterisk" => 55,
        "leftalt" | "alt" => 56,
        "space" | "spacebar" => 57,
        "capslock" => 58,
        "f1" => 59,
        "f2" => 60,
        "f3" => 61,
        "f4" => 62,
        "f5" => 63,
        "f6" => 64,
        "f7" => 65,
        "f8" => 66,
        "f9" => 67,
        "f10" => 68,
        "numlock" => 69,
        "scrolllock" => 70,
        "f11" => 87,
        "f12" => 88,
        "kpenter" => 96,
        "rightctrl" | "rightcontrol" => 97,
        "sysrq" | "print" | "printscreen" => 99,
        "rightalt" | "altgr" => 100,
        "home" => 102,
        "up" => 103,
        "pageup" => 104,
        "left" => 105,
        "right" => 106,
        "end" => 107,
        "down" => 108,
        "pagedown" => 109,
        "insert" => 110,
        "delete" | "del" => 111,
        "mute" => 113,
        "volumedown" => 114,
        "volumeup" => 115,
        "power" => 116,
        "pause" => 119,
        "leftmeta" | "super" | "meta" | "win" | "leftsuper" => 125,
        "rightmeta" | "rightsuper" => 126,
        "menu" => 127,
        _ => return None,
    })
}

fn modifier_code(name: &str) -> Option<u16> {
    Some(match name {
        "ctrl" | "control" | "leftctrl" | "leftcontrol" => 29,
        "rightctrl" => 97,
        "shift" | "leftshift" => 42,
        "rightshift" => 54,
        "alt" | "leftalt" => 56,
        "rightalt" | "altgr" => 100,
        "super" | "meta" | "win" | "leftmeta" | "leftsuper" => 125,
        "rightmeta" | "rightsuper" => 126,
        _ => return None,
    })
}

fn shifted_base(ch: char) -> Option<char> {
    Some(match ch {
        '!' => '1',
        '@' => '2',
        '#' => '3',
        '$' => '4',
        '%' => '5',
        '^' => '6',
        '&' => '7',
        '*' => '8',
        '(' => '9',
        ')' => '0',
        '_' => '-',
        '+' => '=',
        '{' => '[',
        '}' => ']',
        '|' => '\\',
        ':' => ';',
        '"' => '\'',
        '<' => ',',
        '>' => '.',
        '?' => '/',
        '~' => '`',
        _ => return None,
    })
}

/// Resolve `ctrl+shift+t` into modifier codes followed by key codes.
pub fn parse_key_combo(raw: &str) -> Result<Vec<u16>, String> {
    let text = raw.trim();
    if text.is_empty() {
        return Err("keys is required".into());
    }
    if text.len() > 120 {
        return Err("keys is too long".into());
    }
    let tokens: Vec<&str> = text.split('+').map(|part| part.trim()).collect();
    if tokens.iter().any(|part| part.is_empty()) {
        return Err("keys contains an empty token (use key names like plus for +)".into());
    }
    let mut mods: Vec<u16> = Vec::new();
    let mut keys: Vec<u16> = Vec::new();
    for token in tokens {
        let low = token.to_ascii_lowercase();
        if let Some(code) = modifier_code(&low) {
            if !mods.contains(&code) {
                mods.push(code);
            }
            continue;
        }
        if low == "plus" {
            if !mods.contains(&42) {
                mods.push(42);
            }
            keys.push(13);
            continue;
        }
        if token.chars().count() == 1 {
            let ch = token.chars().next().unwrap();
            if let Some(base) = shifted_base(ch) {
                if !mods.contains(&42) {
                    mods.push(42);
                }
                keys.push(key_code(&base.to_string()).ok_or_else(|| format!("unknown key name: {token}"))?);
                continue;
            }
            if ch.is_ascii_uppercase() {
                if !mods.contains(&42) {
                    mods.push(42);
                }
                keys.push(key_code(&low).ok_or_else(|| format!("unknown key name: {token}"))?);
                continue;
            }
        }
        if let Some(code) = key_code(&low) {
            keys.push(code);
            continue;
        }
        return Err(format!("unknown key name: {token}"));
    }
    if mods.is_empty() && keys.is_empty() {
        return Err("keys is required".into());
    }
    let mut all = mods;
    all.extend(keys);
    Ok(all)
}

/// Map one character to (needs_shift, linux key code).
pub fn char_to_key(ch: char) -> Option<(bool, u16)> {
    if ch == '\n' {
        return Some((false, 28));
    }
    if ch == '\t' {
        return Some((false, 15));
    }
    if ch == ' ' {
        return Some((false, 57));
    }
    if !(' '..='~').contains(&ch) {
        return None;
    }
    if ch.is_ascii_lowercase() {
        return key_code(&ch.to_string()).map(|code| (false, code));
    }
    if ch.is_ascii_uppercase() {
        return key_code(&ch.to_ascii_lowercase().to_string()).map(|code| (true, code));
    }
    if ch.is_ascii_digit() {
        return key_code(&ch.to_string()).map(|code| (false, code));
    }
    if let Some(base) = shifted_base(ch) {
        return key_code(&base.to_string()).map(|code| (true, code));
    }
    key_code(&ch.to_string()).map(|code| (false, code))
}

// ───────────────────────────── input backend ─────────────────────────────

pub trait InputBackend: Send + Sync {
    fn move_abs(&self, x: i32, y: i32) -> Result<(), String>;
    fn button(&self, button: MouseButton, down: bool) -> Result<(), String>;
    fn scroll(&self, dx: i32, dy: i32) -> Result<(), String>;
    fn key(&self, code: u16, down: bool) -> Result<(), String>;
    fn cursor_position(&self) -> Option<(i32, i32)>;
}

const EV_SYN: u16 = 0;
const EV_KEY: u16 = 1;
const EV_REL: u16 = 2;
const SYN_REPORT: u16 = 0;
const REL_X: u16 = 0;
const REL_Y: u16 = 1;
const REL_HWHEEL: u16 = 6;
const REL_WHEEL: u16 = 8;

/// Writes `struct input_event` datagrams straight to ydotoold's socket, the
/// same way the `ydotool` client does, but without spawning a process.
pub struct YdotooldBackend {
    path: PathBuf,
    sock: Mutex<Option<UnixDatagram>>,
}

impl YdotooldBackend {
    pub fn new() -> Self {
        let path = std::env::var_os("YDOTOOL_SOCKET")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| match std::env::var_os("XDG_RUNTIME_DIR") {
                Some(dir) if !dir.is_empty() => PathBuf::from(dir).join(".ydotool_socket"),
                _ => PathBuf::from("/tmp/.ydotool_socket"),
            });
        Self {
            path,
            sock: Mutex::new(None),
        }
    }

    fn emit(&self, ty: u16, code: u16, value: i32) -> Result<(), String> {
        let mut guard = self.sock.lock().unwrap_or_else(|e| e.into_inner());
        if guard.is_none() {
            let sock = UnixDatagram::unbound().map_err(|err| format!("ydotool socket failed: {err}"))?;
            sock.connect(&self.path).map_err(|err| {
                if err.kind() == std::io::ErrorKind::NotFound
                    || err.kind() == std::io::ErrorKind::ConnectionRefused
                {
                    "ydotoold is not running. Start it with `systemctl --user enable --now ydotool.service`.".to_string()
                } else {
                    format!("cannot connect to ydotoold socket {}: {err}", self.path.display())
                }
            })?;
            *guard = Some(sock);
        }
        // struct input_event on 64-bit Linux: timeval (16 bytes) + type (u16)
        // + code (u16) + value (i32). ydotool leaves the timestamp zero.
        let mut buf = [0u8; 24];
        buf[16..18].copy_from_slice(&ty.to_le_bytes());
        buf[18..20].copy_from_slice(&code.to_le_bytes());
        buf[20..24].copy_from_slice(&value.to_le_bytes());
        let result = guard.as_ref().unwrap().send(&buf);
        match result {
            Ok(n) if n == buf.len() => Ok(()),
            Ok(_) => Err("ydotool socket sent a short message".into()),
            Err(err) => {
                *guard = None;
                Err(format!("ydotoold socket failed: {err}"))
            }
        }
    }

    fn emit_sync(&self, ty: u16, code: u16, value: i32) -> Result<(), String> {
        self.emit(ty, code, value)?;
        self.emit(EV_SYN, SYN_REPORT, 0)
    }
}

impl Default for YdotooldBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl InputBackend for YdotooldBackend {
    fn move_abs(&self, x: i32, y: i32) -> Result<(), String> {
        // Same event sequence as `ydotool mousemove --absolute`.
        self.emit(EV_REL, REL_X, i32::MIN)?;
        self.emit(EV_REL, REL_Y, i32::MIN)?;
        self.emit(EV_SYN, SYN_REPORT, 0)?;
        self.emit(EV_REL, REL_X, x)?;
        self.emit(EV_REL, REL_Y, y)?;
        self.emit(EV_SYN, SYN_REPORT, 0)
    }

    fn button(&self, button: MouseButton, down: bool) -> Result<(), String> {
        self.emit_sync(EV_KEY, button.key_code(), if down { 1 } else { 0 })
    }

    fn scroll(&self, dx: i32, dy: i32) -> Result<(), String> {
        self.emit(EV_REL, REL_HWHEEL, dx)?;
        self.emit(EV_REL, REL_WHEEL, dy)?;
        self.emit(EV_SYN, SYN_REPORT, 0)
    }

    fn key(&self, code: u16, down: bool) -> Result<(), String> {
        self.emit_sync(EV_KEY, code, if down { 1 } else { 0 })
    }

    fn cursor_position(&self) -> Option<(i32, i32)> {
        let output = Command::new("hyprctl").arg("cursorpos").output().ok()?;
        if !output.status.success() {
            return None;
        }
        let text = String::from_utf8_lossy(&output.stdout);
        let (x_raw, y_raw) = text.trim().split_once(',')?;
        let x: i32 = x_raw.trim().parse().ok()?;
        let y: i32 = y_raw.trim().parse().ok()?;
        if x < 0 || y < 0 {
            return None;
        }
        Some((x, y))
    }
}

// ───────────────────────────── shared state ─────────────────────────────

#[derive(Default)]
pub struct SharedExecState {
    pub runs: Mutex<HashMap<String, Arc<AtomicBool>>>,
    pub exec_lock: Mutex<()>,
    pub last_frame: Mutex<Option<u64>>,
    pub last_pointer: Mutex<Option<(i32, i32)>>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|err| err.into_inner())
}

// ───────────────────────────── execution ─────────────────────────────

pub fn screenshot_dir() -> PathBuf {
    let base = std::env::var_os("XDG_CACHE_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var_os("HOME")
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("/tmp"))
                .join(".cache")
        });
    base.join("hexin").join("hexinagent").join("screenshots")
}

fn capture_screenshot(region: Option<&str>, monitor: Option<&str>) -> Result<PathBuf, String> {
    let folder = screenshot_dir();
    fs::create_dir_all(&folder).map_err(|err| format!("cannot create the screenshot folder: {err}"))?;
    let _ = fs::set_permissions(&folder, fs::Permissions::from_mode(0o700));
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default();
    let path = folder.join(format!("fastact-{stamp}.png"));
    let mut command = Command::new("grim");
    command.args(["-t", "png"]);
    if let Some(region) = region {
        command.args(["-g", region]);
    }
    if let Some(monitor) = monitor {
        command.args(["-o", monitor]);
    }
    command.arg(&path);
    let output = command
        .output()
        .map_err(|err| {
            if err.kind() == std::io::ErrorKind::NotFound {
                "grim is not installed".to_string()
            } else {
                format!("grim failed: {err}")
            }
        })?;
    if !output.status.success() || !path.is_file() {
        let detail = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let detail = if detail.is_empty() {
            String::from_utf8_lossy(&output.stdout).trim().to_string()
        } else {
            detail
        };
        return Err(format!(
            "grim failed: {}",
            if detail.is_empty() {
                "no output".to_string()
            } else {
                detail
            }
        ));
    }
    let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    Ok(path)
}

fn frame_hash(path: &Path) -> Result<u64, String> {
    let data = fs::read(path).map_err(|err| format!("cannot read screenshot: {err}"))?;
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in data {
        hash ^= byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    Ok(hash)
}

/// Decide whether a verification point passed.
pub fn evaluate_verify(previous: Option<u64>, current: u64, expect: Expect) -> Result<bool, String> {
    match expect {
        Expect::Changed => Ok(previous.is_none() || previous != Some(current)),
        Expect::Same => match previous {
            Some(prev) => Ok(prev == current),
            None => Err("expect `same` needs an earlier screenshot in the same batch".into()),
        },
    }
}

fn sleep_with_stop(
    seconds: f64,
    cancel: &AtomicBool,
    deadline: Instant,
) -> Result<(), String> {
    let end = Instant::now() + Duration::from_secs_f64(seconds.max(0.0));
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(STOP_CANCELLED.into());
        }
        let now = Instant::now();
        if now >= deadline {
            return Err(STOP_TIMEOUT.into());
        }
        if now >= end {
            return Ok(());
        }
        let next = end.min(deadline);
        thread::sleep((next - now).min(Duration::from_millis(20)));
    }
}

fn stop_check(cancel: &AtomicBool, deadline: Instant) -> Result<(), String> {
    if cancel.load(Ordering::SeqCst) {
        return Err(STOP_CANCELLED.into());
    }
    if Instant::now() >= deadline {
        return Err(STOP_TIMEOUT.into());
    }
    Ok(())
}

fn map_stop(err: String) -> (&'static str, String) {
    if err == STOP_CANCELLED {
        ("cancelled", "Cancelled by the user.".to_string())
    } else if err == STOP_TIMEOUT {
        ("timeout", "The action batch timed out.".to_string())
    } else {
        ("failed", err)
    }
}

/// Execute a validated action batch locally. Returns the structured result.
pub fn execute_actions(
    actions: &[Action],
    id: &str,
    timeout: Duration,
    backend: &dyn InputBackend,
    cancel: &AtomicBool,
    shared: &SharedExecState,
) -> Value {
    let started = Instant::now();
    let deadline = started + timeout;
    let mut results: Vec<Value> = Vec::new();
    let mut held: Vec<u16> = Vec::new();
    let mut screenshots: Vec<String> = Vec::new();
    let mut previous_frame: Option<u64> = *lock(&shared.last_frame);
    let mut status = "completed";
    let mut error = String::new();
    let mut dispatch_mark = started;

    for (index, action) in actions.iter().enumerate() {
        if cancel.load(Ordering::SeqCst) {
            status = "cancelled";
            error = "Cancelled by the user.".into();
            break;
        }
        if Instant::now() >= deadline {
            status = "timeout";
            error = "The action batch timed out.".into();
            break;
        }
        let action_start = Instant::now();
        let dispatch_ms = action_start.duration_since(dispatch_mark).as_secs_f64() * 1000.0;
        let mut input_ms = 0.0;
        let mut screenshot_ms = 0.0;
        let mut detail = String::new();
        let mut step_ok = true;
        let mut step_error = String::new();
        let input_start = Instant::now();

        let outcome: Result<(), String> = match action {
            Action::Move { x, y } => backend.move_abs(*x, *y).map(|_| {
                *lock(&shared.last_pointer) = Some((*x, *y));
                detail = format!("Moved the pointer to {x},{y}.");
            }),
            Action::Click {
                x,
                y,
                button,
                count,
            } => (|| -> Result<(), String> {
                if let (Some(x), Some(y)) = (x, y) {
                    backend.move_abs(*x, *y)?;
                    *lock(&shared.last_pointer) = Some((*x, *y));
                }
                for n in 0..*count {
                    stop_check(cancel, deadline)?;
                    backend.button(*button, true)?;
                    thread::sleep(Duration::from_millis(20));
                    backend.button(*button, false)?;
                    if n + 1 < *count {
                        stop_check(cancel, deadline)?;
                        thread::sleep(Duration::from_millis(40));
                    }
                }
                let times = if *count > 1 {
                    format!(" ×{count}")
                } else {
                    String::new()
                };
                let at = match (x, y) {
                    (Some(x), Some(y)) => format!(" at {x},{y}"),
                    _ => String::new(),
                };
                detail = format!("{}-clicked{times}{at}.", button.label());
                Ok(())
            })(),
            Action::Scroll { direction, dx, dy } => backend.scroll(*dx, *dy).map(|_| {
                detail = format!("Scrolled {direction} by {}.", dx.abs().max(dy.abs()));
            }),
            Action::Drag {
                from,
                to,
                button,
                duration,
            } => (|| -> Result<(), String> {
                let origin = match from {
                    Some((x, y)) => Some((*x, *y)),
                    None => (*lock(&shared.last_pointer))
                        .or_else(|| backend.cursor_position()),
                };
                let (from_x, from_y) = match origin {
                    Some(point) => point,
                    None => {
                        return Err(
                            "cannot read the pointer position; give from_x and from_y".into(),
                        )
                    }
                };
                backend.move_abs(from_x, from_y)?;
                backend.button(*button, true)?;
                let steps = ((duration * 24.0) as i32).clamp(2, 20);
                let mut drag_result = Ok(());
                for step in 1..=steps {
                    if let Err(err) = stop_check(cancel, deadline) {
                        drag_result = Err(err);
                        break;
                    }
                    let x = from_x + ((to.0 - from_x) as f64 * step as f64 / steps as f64).round() as i32;
                    let y = from_y + ((to.1 - from_y) as f64 * step as f64 / steps as f64).round() as i32;
                    if let Err(err) = backend.move_abs(x, y) {
                        drag_result = Err(err);
                        break;
                    }
                    *lock(&shared.last_pointer) = Some((x, y));
                    thread::sleep(Duration::from_secs_f64(*duration / steps as f64));
                }
                let release = backend.button(*button, false);
                drag_result?;
                release?;
                detail = format!(
                    "Dragged the {} button from {from_x},{from_y} to {},{} over {duration:.2}s.",
                    button.label(),
                    to.0,
                    to.1
                );
                Ok(())
            })(),
            Action::Type { text } => (|| -> Result<(), String> {
                let mut count = 0usize;
                for ch in text.chars() {
                    stop_check(cancel, deadline)?;
                    let Some((shift, code)) = char_to_key(ch) else {
                        return Err(format!("unsupported character `{ch}` in text"));
                    };
                    if shift {
                        backend.key(42, true)?;
                    }
                    backend.key(code, true)?;
                    thread::sleep(Duration::from_millis(6));
                    backend.key(code, false)?;
                    if shift {
                        backend.key(42, false)?;
                    }
                    thread::sleep(Duration::from_millis(6));
                    count += 1;
                }
                detail = format!("Typed {count} characters.");
                Ok(())
            })(),
            Action::Key {
                label,
                codes,
                mode,
                repeat,
            } => (|| -> Result<(), String> {
                match mode {
                    KeyMode::Tap => {
                        for _ in 0..*repeat {
                            for code in codes {
                                stop_check(cancel, deadline)?;
                                backend.key(*code, true)?;
                                thread::sleep(Duration::from_millis(18));
                            }
                            for code in codes.iter().rev() {
                                stop_check(cancel, deadline)?;
                                backend.key(*code, false)?;
                                thread::sleep(Duration::from_millis(18));
                            }
                        }
                    }
                    KeyMode::Down => {
                        for code in codes {
                            stop_check(cancel, deadline)?;
                            backend.key(*code, true)?;
                            thread::sleep(Duration::from_millis(18));
                            if !held.contains(code) {
                                held.push(*code);
                            }
                        }
                    }
                    KeyMode::Up => {
                        for code in codes {
                            stop_check(cancel, deadline)?;
                            backend.key(*code, false)?;
                            thread::sleep(Duration::from_millis(18));
                            held.retain(|item| item != code);
                        }
                    }
                }
                let times = if *repeat > 1 {
                    format!(" ×{repeat}")
                } else {
                    String::new()
                };
                let verb = match mode {
                    KeyMode::Tap => "Pressed",
                    KeyMode::Down => "Held down",
                    KeyMode::Up => "Released",
                };
                detail = format!("{verb} {label}{times} ({mode}).", mode = mode.label());
                Ok(())
            })(),
            Action::Wait { seconds } => sleep_with_stop(*seconds, cancel, deadline).map(|_| {
                detail = format!("Waited {seconds:.2}s.");
            }),
            Action::Screenshot {
                region,
                monitor,
                expect,
            } => (|| -> Result<(), String> {
                let ss_start = Instant::now();
                let path = capture_screenshot(region.as_deref(), monitor.as_deref())?;
                screenshot_ms = ss_start.elapsed().as_secs_f64() * 1000.0;
                let hash = frame_hash(&path)?;
                screenshots.push(path.display().to_string());
                let target = match (region, monitor) {
                    (Some(region), _) => format!("region {region}"),
                    (None, Some(monitor)) => format!("monitor {monitor}"),
                    _ => "whole screen".to_string(),
                };
                if let Some(expect) = expect {
                    let passed = evaluate_verify(previous_frame, hash, *expect)?;
                    if !passed {
                        detail = format!(
                            "Screenshot ({target}) did not match expectation `{}`: {}",
                            expect.label(),
                            path.display()
                        );
                        return Err(detail.clone());
                    }
                    detail = format!(
                        "Screenshot ({target}) verified `{}`: {}",
                        expect.label(),
                        path.display()
                    );
                } else {
                    detail = format!("Screenshot ({target}) captured: {}", path.display());
                }
                previous_frame = Some(hash);
                *lock(&shared.last_frame) = Some(hash);
                Ok(())
            })(),
        };

        if matches!(
            action,
            Action::Move { .. }
                | Action::Click { .. }
                | Action::Scroll { .. }
                | Action::Drag { .. }
                | Action::Type { .. }
                | Action::Key { .. }
        ) {
            input_ms = input_start.elapsed().as_secs_f64() * 1000.0;
        }

        if let Err(err) = outcome {
            if err == STOP_CANCELLED || err == STOP_TIMEOUT {
                let (stop_status, stop_message) = map_stop(err);
                status = stop_status;
                error = stop_message.clone();
                step_ok = false;
                step_error = stop_message;
            } else if error.is_empty() && detail.contains("did not match expectation") {
                status = "verify_failed";
                error = err.clone();
                step_ok = false;
                step_error = err.clone();
            } else {
                status = "failed";
                error = err.clone();
                step_ok = false;
                step_error = err.clone();
            }
        }

        let total_ms = action_start.elapsed().as_secs_f64() * 1000.0;
        let mut entry = json!({
            "index": index,
            "action": action.label(),
            "ok": step_ok,
            "detail": if step_ok { detail.clone() } else { step_error.clone() },
            "dispatchMs": dispatch_ms,
            "inputMs": input_ms,
            "screenshotMs": screenshot_ms,
            "totalMs": total_ms,
        });
        if !step_ok {
            entry["error"] = json!(step_error);
        }
        results.push(entry);
        dispatch_mark = Instant::now();
        if !step_ok {
            break;
        }
    }

    // Always release keys held by `key down` actions.
    for code in held.iter().rev() {
        let _ = backend.key(*code, false);
    }

    let total_ms = started.elapsed().as_secs_f64() * 1000.0;
    let ok = status == "completed";
    let last_screenshot = screenshots.last().cloned().unwrap_or_default();
    let mut out = json!({
        "ok": ok,
        "id": id,
        "status": status,
        "totalMs": total_ms,
        "results": results,
        "screenshots": screenshots,
        "lastScreenshot": last_screenshot,
        "engine": "fastact-rs",
    });
    if !error.is_empty() {
        out["error"] = json!(error);
    }
    out
}

// ───────────────────────────── service ─────────────────────────────

pub fn socket_path() -> PathBuf {
    if let Some(override_path) = std::env::var_os("HEXIN_FASTACT_SOCKET") {
        if !override_path.is_empty() {
            return PathBuf::from(override_path);
        }
    }
    if let Some(runtime) = std::env::var_os("XDG_RUNTIME_DIR") {
        if !runtime.is_empty() {
            return PathBuf::from(runtime).join("hexin-fastact.sock");
        }
    }
    PathBuf::from(format!("/tmp/hexin-fastact-{}.sock", current_uid()))
}

fn current_uid() -> u32 {
    unsafe extern "C" {
        fn getuid() -> u32;
    }
    unsafe { getuid() }
}

pub fn serve() -> HexinResult<()> {
    let path = socket_path();
    if UnixStream::connect(&path).is_ok() {
        return Err(format!("FastAct service is already running at {}", path.display()).into());
    }
    let _ = fs::remove_file(&path);
    let listener = UnixListener::bind(&path)
        .map_err(|err| format!("cannot bind {}: {err}", path.display()))?;
    let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    let state = Arc::new(SharedExecState::default());
    let backend: Arc<dyn InputBackend> = Arc::new(YdotooldBackend::new());
    eprintln!("hexin fastact: listening on {}", path.display());
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                let state = Arc::clone(&state);
                let backend = Arc::clone(&backend);
                thread::spawn(move || {
                    if let Err(err) = handle_connection(stream, &state, backend.as_ref()) {
                        eprintln!("hexin fastact: connection error: {err}");
                    }
                });
            }
            Err(_) => break,
        }
    }
    Ok(())
}

fn handle_connection(
    stream: UnixStream,
    state: &SharedExecState,
    backend: &dyn InputBackend,
) -> Result<(), String> {
    let mut writer = stream.try_clone().map_err(|err| err.to_string())?;
    let reader = BufReader::new(stream);
    let mut line = String::new();
    let mut reader = reader;
    let read = reader.read_line(&mut line).map_err(|err| err.to_string())?;
    if read == 0 {
        return Ok(());
    }
    let response = handle_request(line.trim(), state, backend);
    let payload = format!("{response}\n");
    writer
        .write_all(payload.as_bytes())
        .map_err(|err| err.to_string())?;
    let _ = writer.flush();
    Ok(())
}

fn handle_request(line: &str, state: &SharedExecState, backend: &dyn InputBackend) -> Value {
    let request: Value = match serde_json::from_str(line) {
        Ok(value) => value,
        Err(err) => return json!({"ok": false, "status": "invalid", "error": format!("invalid JSON: {err}")}),
    };
    let kind = request.get("type").and_then(Value::as_str).unwrap_or("");
    match kind {
        "ping" => json!({
            "ok": true,
            "service": "fastact",
            "pid": std::process::id(),
            "socket": socket_path().display().to_string(),
        }),
        "cancel" => {
            let id = request.get("id").and_then(Value::as_str).unwrap_or("");
            let token = lock(&state.runs).get(id).cloned();
            match token {
                Some(token) => {
                    token.store(true, Ordering::SeqCst);
                    json!({"ok": true, "cancelled": true, "id": id})
                }
                None => json!({"ok": false, "cancelled": false, "id": id, "error": "no running batch with that id"}),
            }
        }
        "run" => {
            let id = request
                .get("id")
                .and_then(Value::as_str)
                .filter(|value| !value.is_empty())
                .map(|value| value.to_string())
                .unwrap_or_else(|| format!("run-{}", now_nanos()));
            let mut args = serde_json::Map::new();
            if let Some(value) = request.get("actions") {
                args.insert("actions".to_string(), value.clone());
            }
            if let Some(value) = request.get("timeout") {
                args.insert("timeout".to_string(), value.clone());
            }
            let (actions, timeout) = match parse_sequence(&Value::Object(args)) {
                Ok(parsed) => parsed,
                Err(err) => {
                    return json!({
                        "ok": false,
                        "id": id,
                        "status": "invalid",
                        "error": err,
                        "results": [],
                    });
                }
            };
            let cancel = Arc::new(AtomicBool::new(false));
            lock(&state.runs).insert(id.clone(), Arc::clone(&cancel));
            // One batch executes at a time so input events never interleave.
            let _guard = lock(&state.exec_lock);
            let result = execute_actions(
                &actions,
                &id,
                Duration::from_secs_f64(timeout),
                backend,
                &cancel,
                state,
            );
            lock(&state.runs).remove(&id);
            result
        }
        other => json!({"ok": false, "status": "invalid", "error": format!("unknown request type `{other}`")}),
    }
}

fn now_nanos() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default()
}

fn connect_service() -> Option<UnixStream> {
    UnixStream::connect(socket_path()).ok()
}

fn ensure_service() -> HexinResult<()> {
    if connect_service().is_some() {
        return Ok(());
    }
    let exe = std::env::current_exe()?;
    Command::new(exe)
        .args(["agent", "fastact", "serve"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    let deadline = Instant::now() + Duration::from_secs(3);
    while Instant::now() < deadline {
        if connect_service().is_some() {
            return Ok(());
        }
        thread::sleep(Duration::from_millis(50));
    }
    Err("FastAct service did not start".into())
}

fn send_request(request: &Value) -> HexinResult<Value> {
    ensure_service()?;
    let stream = UnixStream::connect(socket_path())?;
    stream.set_read_timeout(Some(Duration::from_secs(MAX_TIMEOUT as u64 + 10)))?;
    let mut writer = stream.try_clone()?;
    let payload = format!("{request}\n");
    writer.write_all(payload.as_bytes())?;
    writer.flush()?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line)?;
    if line.trim().is_empty() {
        return Err("FastAct service closed the connection".into());
    }
    Ok(serde_json::from_str(line.trim())?)
}

// ───────────────────────────── CLI ─────────────────────────────

#[derive(Subcommand)]
pub enum FastactAction {
    /// Run the persistent FastAct automation service in the foreground.
    Serve,
    /// Execute a validated JSON action sequence through the service.
    Run {
        /// JSON array of actions (or `-` to read it from stdin).
        actions: String,
        /// Batch timeout in seconds.
        #[arg(long, default_value_t = DEFAULT_TIMEOUT)]
        timeout: f64,
    },
    /// Check whether the FastAct service is running.
    Status,
    /// Cancel a running batch by its id.
    Cancel { id: String },
}

pub fn dispatch(action: FastactAction) -> HexinResult<()> {
    match action {
        FastactAction::Serve => serve(),
        FastactAction::Status => {
            let response = send_request(&json!({"type": "ping"}))?;
            println!("{}", serde_json::to_string_pretty(&response)?);
            Ok(())
        }
        FastactAction::Run { actions, timeout } => {
            let raw = if actions == "-" {
                let mut buffer = String::new();
                std::io::Read::read_to_string(&mut std::io::stdin(), &mut buffer)?;
                buffer
            } else {
                actions
            };
            let parsed: Value = serde_json::from_str(&raw)
                .map_err(|err| format!("actions must be valid JSON: {err}"))?;
            let list = if parsed.is_array() {
                parsed
            } else if parsed.is_object() && parsed.get("actions").is_some() {
                parsed
            } else {
                return Err("actions must be a JSON array or an object with an `actions` list".into());
            };
            if !(0.1..=MAX_TIMEOUT).contains(&timeout) {
                return Err(format!("timeout must be between 0.1 and {MAX_TIMEOUT} seconds").into());
            }
            let request = json!({
                "type": "run",
                "id": format!("cli-{}", now_nanos()),
                "actions": list.get("actions").cloned().unwrap_or(list.clone()),
                "timeout": timeout,
            });
            let response = send_request(&request)?;
            println!("{}", serde_json::to_string_pretty(&response)?);
            Ok(())
        }
        FastactAction::Cancel { id } => {
            let response = send_request(&json!({"type": "cancel", "id": id}))?;
            println!("{}", serde_json::to_string_pretty(&response)?);
            Ok(())
        }
    }
}

// ───────────────────────────── tests ─────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    struct MockBackend {
        calls: Mutex<Vec<String>>,
        fail_on: Option<String>,
        pointer: Mutex<Option<(i32, i32)>>,
    }

    impl MockBackend {
        fn new() -> Self {
            Self {
                calls: Mutex::new(Vec::new()),
                fail_on: None,
                pointer: Mutex::new(Some((10, 20))),
            }
        }
        fn failing(op: &str) -> Self {
            Self {
                calls: Mutex::new(Vec::new()),
                fail_on: Some(op.to_string()),
                pointer: Mutex::new(Some((10, 20))),
            }
        }
        fn calls(&self) -> Vec<String> {
            self.calls.lock().unwrap().clone()
        }
    }

    impl InputBackend for MockBackend {
        fn move_abs(&self, x: i32, y: i32) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("move:{x},{y}"));
            if self.fail_on.as_deref() == Some("move") {
                return Err("mock move failure".into());
            }
            *self.pointer.lock().unwrap() = Some((x, y));
            Ok(())
        }
        fn button(&self, button: MouseButton, down: bool) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!(
                "button:{}:{down}",
                button.label()
            ));
            if self.fail_on.as_deref() == Some("button") {
                return Err("mock button failure".into());
            }
            Ok(())
        }
        fn scroll(&self, dx: i32, dy: i32) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("scroll:{dx},{dy}"));
            Ok(())
        }
        fn key(&self, code: u16, down: bool) -> Result<(), String> {
            self.calls.lock().unwrap().push(format!("key:{code}:{down}"));
            if self.fail_on.as_deref() == Some("key") {
                return Err("mock key failure".into());
            }
            Ok(())
        }
        fn cursor_position(&self) -> Option<(i32, i32)> {
            *self.pointer.lock().unwrap()
        }
    }

    fn run(actions: &[Action], timeout_secs: f64, backend: &dyn InputBackend) -> Value {
        let state = SharedExecState::default();
        let cancel = AtomicBool::new(false);
        execute_actions(
            actions,
            "test",
            Duration::from_secs_f64(timeout_secs),
            backend,
            &cancel,
            &state,
        )
    }

    #[test]
    fn accepts_full_sequence_with_defaults() {
        let raw = json!({
            "actions": [
                {"action": "move", "x": 100, "y": 200},
                {"action": "click", "x": 100, "y": 200, "button": "right", "count": 2},
                {"action": "scroll", "direction": "up", "amount": 5},
                {"action": "drag", "from_x": 1, "from_y": 2, "to_x": 30, "to_y": 40},
                {"action": "type", "text": "Hello, World!\n"},
                {"action": "key", "keys": "ctrl+shift+t"},
                {"action": "key", "keys": ["ctrl", "c"], "mode": "down"},
                {"action": "wait", "seconds": 0.1},
                {"action": "screenshot", "region": "0,0 100x100", "expect": "changed"}
            ],
            "timeout": 12
        });
        let (actions, timeout) = parse_sequence(&raw).unwrap();
        assert_eq!(timeout, 12.0);
        assert_eq!(actions.len(), 9);
        assert_eq!(actions[0], Action::Move { x: 100, y: 200 });
        assert_eq!(
            actions[1],
            Action::Click {
                x: Some(100),
                y: Some(200),
                button: MouseButton::Right,
                count: 2
            }
        );
        assert_eq!(actions[4], Action::Type { text: "Hello, World!\n".into() });
        assert_eq!(
            actions[5],
            Action::Key {
                label: "ctrl+shift+t".into(),
                codes: vec![29, 42, 20],
                mode: KeyMode::Tap,
                repeat: 1
            }
        );
        assert_eq!(
            actions[6],
            Action::Key {
                label: "ctrl+c".into(),
                codes: vec![29, 46],
                mode: KeyMode::Down,
                repeat: 1
            }
        );
        assert_eq!(
            actions[7],
            Action::Wait { seconds: 0.1 }
        );
        assert_eq!(
            actions[8],
            Action::Screenshot {
                region: Some("0,0 100x100".into()),
                monitor: None,
                expect: Some(Expect::Changed)
            }
        );
    }

    #[test]
    fn rejects_malformed_and_unsupported_actions() {
        let cases: Vec<(Value, &str)> = vec![
            (json!("not an object"), "must be an object"),
            (json!({}), "actions must be a non-empty list"),
            (json!({"actions": []}), "non-empty"),
            (json!({"actions": [{"action": "bogus"}]}), "unsupported action"),
            (json!({"actions": [{"action": "move", "x": 1}]}), "y is required"),
            (json!({"actions": [{"action": "move", "x": true, "y": 1}]}), "must be an integer"),
            (json!({"actions": [{"action": "move", "x": -1, "y": 1}]}), "out of range"),
            (json!({"actions": [{"action": "move", "x": 1, "y": 1, "extra": 1}]}), "unsupported field"),
            (json!({"actions": [{"action": "click", "x": 1}]}), "both x and y"),
            (json!({"actions": [{"action": "click", "button": "side"}]}), "left, right or middle"),
            (json!({"actions": [{"action": "click", "count": 9}]}), "between 1 and 5"),
            (json!({"actions": [{"action": "scroll", "direction": "diagonal"}]}), "up, down, left or right"),
            (json!({"actions": [{"action": "drag", "to_x": 1}]}), "to_y is required"),
            (json!({"actions": [{"action": "drag", "to_x": 1, "to_y": 2, "duration": 9}]}), "between 0.05 and 3"),
            (json!({"actions": [{"action": "type", "text": ""}]}), "text is required"),
            (json!({"actions": [{"action": "type", "text": "héllo"}]}), "unsupported character"),
            (json!({"actions": [{"action": "key", "keys": "not-a-key"}]}), "unknown key name"),
            (json!({"actions": [{"action": "key", "keys": "enter", "mode": "sideways"}]}), "tap, down or up"),
            (json!({"actions": [{"action": "key", "keys": "enter", "repeat": 40}]}), "between 1 and 20"),
            (json!({"actions": [{"action": "key", "keys": "enter", "mode": "down", "repeat": 2}]}), "mode tap"),
            (json!({"actions": [{"action": "wait", "seconds": 99}]}), "between 0 and 30"),
            (json!({"actions": [{"action": "screenshot", "region": "bad"}]}), "region must look like"),
            (json!({"actions": [{"action": "screenshot", "monitor": "bad mon"}]}), "invalid characters"),
            (json!({"actions": [{"action": "screenshot", "expect": "maybe"}]}), "changed"),
            (json!({"actions": [{"action": "click", "sensitive": "yes"}]}), "sensitive must be true or false"),
            (json!({"actions": [{"action": "move", "x": 1, "y": 1}], "timeout": 999}), "timeout must be"),
            (json!({"actions": [{"action": "move", "x": 1, "y": 1}], "extra": 1}), "unsupported field"),
        ];
        for (value, needle) in cases {
            let err = parse_sequence(&value).unwrap_err();
            assert!(
                err.contains(needle),
                "expected `{needle}` in `{err}` for {value}"
            );
        }
        let many: Vec<Value> = (0..=MAX_ACTIONS)
            .map(|_| json!({"action": "move", "x": 1, "y": 1}))
            .collect();
        assert!(parse_sequence(&json!({"actions": many})).unwrap_err().contains("too many"));
    }

    #[test]
    fn key_combos_match_the_python_backend() {
        assert_eq!(parse_key_combo("ctrl+shift+t").unwrap(), vec![29, 42, 20]);
        assert_eq!(parse_key_combo("A").unwrap(), vec![42, 30]);
        assert_eq!(parse_key_combo("?").unwrap(), vec![42, 53]);
        assert_eq!(parse_key_combo("ctrl+plus").unwrap(), vec![29, 42, 13]);
        assert_eq!(parse_key_combo("enter").unwrap(), vec![28]);
        assert_eq!(parse_key_combo("super+shift+s").unwrap(), vec![125, 42, 31]);
        assert_eq!(parse_key_combo("ctrl+c").unwrap(), vec![29, 46]);
        assert!(parse_key_combo("").is_err());
        assert!(parse_key_combo("ctrl+").is_err());
        assert_eq!(char_to_key('a'), Some((false, 30)));
        assert_eq!(char_to_key('A'), Some((true, 30)));
        assert_eq!(char_to_key('!'), Some((true, 2)));
        assert_eq!(char_to_key(' '), Some((false, 57)));
        assert_eq!(char_to_key('\n'), Some((false, 28)));
        assert_eq!(char_to_key('é'), None);
    }

    #[test]
    fn executes_batch_and_reports_structured_metrics() {
        let backend = MockBackend::new();
        let actions = parse_sequence(&json!({
            "actions": [
                {"action": "click", "x": 5, "y": 6, "button": "left"},
                {"action": "type", "text": "A"},
                {"action": "key", "keys": "ctrl+c"},
                {"action": "scroll", "direction": "down", "amount": 2},
                {"action": "wait", "seconds": 0.02}
            ]
        }))
        .unwrap()
        .0;
        let result = run(&actions, 5.0, &backend);
        assert_eq!(result["ok"], true);
        assert_eq!(result["status"], "completed");
        assert_eq!(result["results"].as_array().unwrap().len(), 5);
        assert!(result["totalMs"].as_f64().unwrap() >= 0.0);
        for entry in result["results"].as_array().unwrap() {
            assert!(entry.get("dispatchMs").is_some());
            assert!(entry.get("inputMs").is_some());
            assert!(entry.get("screenshotMs").is_some());
            assert!(entry.get("totalMs").is_some());
            assert_eq!(entry["ok"], true);
        }
        let calls = backend.calls();
        assert_eq!(calls[0], "move:5,6");
        assert!(calls.contains(&"button:left:true".to_string()));
        assert!(calls.contains(&"key:42:true".to_string())); // shift for 'A'
        assert!(calls.contains(&"key:30:false".to_string()));
        assert!(calls.contains(&"scroll:0,-2".to_string()));
    }

    #[test]
    fn failure_stops_and_releases_held_keys() {
        let backend = MockBackend::failing("move");
        let actions = parse_sequence(&json!({
            "actions": [
                {"action": "key", "keys": "ctrl", "mode": "down"},
                {"action": "move", "x": 1, "y": 1},
                {"action": "click"}
            ]
        }))
        .unwrap()
        .0;
        let result = run(&actions, 5.0, &backend);
        assert_eq!(result["ok"], false);
        assert_eq!(result["status"], "failed");
        assert_eq!(result["results"].as_array().unwrap().len(), 2);
        let calls = backend.calls();
        // ctrl pressed, then released by the failure cleanup.
        assert_eq!(calls[0], "key:29:true");
        let last = calls.last().unwrap();
        assert_eq!(last, "key:29:false");
        assert!(!calls.contains(&"button:left:true".to_string()));
    }

    #[test]
    fn cancellation_stops_a_waiting_batch_quickly() {
        let state = SharedExecState::default();
        let cancel = Arc::new(AtomicBool::new(false));
        let backend = MockBackend::new();
        let actions = parse_sequence(&json!({
            "actions": [
                {"action": "key", "keys": "ctrl", "mode": "down"},
                {"action": "wait", "seconds": 10},
                {"action": "click"}
            ]
        }))
        .unwrap()
        .0;
        let flag = Arc::clone(&cancel);
        let handle = thread::spawn(move || {
            thread::sleep(Duration::from_millis(80));
            flag.store(true, Ordering::SeqCst);
        });
        let started = Instant::now();
        let result = execute_actions(
            &actions,
            "cancel-test",
            Duration::from_secs(5),
            &backend,
            &cancel,
            &state,
        );
        handle.join().unwrap();
        assert!(started.elapsed() < Duration::from_secs(2));
        assert_eq!(result["ok"], false);
        assert_eq!(result["status"], "cancelled");
        assert_eq!(result["results"].as_array().unwrap().len(), 2);
        let calls = backend.calls();
        assert_eq!(calls.last().unwrap(), "key:29:false");
        assert!(!calls.contains(&"button:left:true".to_string()));
    }

    #[test]
    fn timeout_stops_a_waiting_batch() {
        let backend = MockBackend::new();
        let actions = parse_sequence(&json!({
            "actions": [
                {"action": "wait", "seconds": 5},
                {"action": "click"}
            ]
        }))
        .unwrap()
        .0;
        let started = Instant::now();
        let result = run(&actions, 0.1, &backend);
        assert!(started.elapsed() < Duration::from_secs(2));
        assert_eq!(result["ok"], false);
        assert_eq!(result["status"], "timeout");
        assert!(!backend.calls().contains(&"button:left:true".to_string()));
    }

    #[test]
    fn verify_helpers_detect_unexpected_state() {
        assert_eq!(evaluate_verify(None, 1, Expect::Changed), Ok(true));
        assert_eq!(evaluate_verify(Some(1), 2, Expect::Changed), Ok(true));
        assert_eq!(evaluate_verify(Some(1), 1, Expect::Changed), Ok(false));
        assert_eq!(evaluate_verify(Some(1), 1, Expect::Same), Ok(true));
        assert_eq!(evaluate_verify(Some(1), 2, Expect::Same), Ok(false));
        assert!(evaluate_verify(None, 1, Expect::Same).is_err());
    }

    #[test]
    fn service_validates_requests_without_running_them() {
        let state = SharedExecState::default();
        let backend = MockBackend::new();
        let bad = handle_request("not json", &state, &backend);
        assert_eq!(bad["ok"], false);
        assert_eq!(bad["status"], "invalid");

        let unknown = handle_request(r#"{"type":"bogus"}"#, &state, &backend);
        assert_eq!(unknown["status"], "invalid");

        let invalid_run = handle_request(
            r#"{"type":"run","id":"x","actions":[{"action":"explode"}]}"#,
            &state,
            &backend,
        );
        assert_eq!(invalid_run["ok"], false);
        assert_eq!(invalid_run["status"], "invalid");
        assert!(invalid_run["error"].as_str().unwrap().contains("unsupported action"));
        assert!(backend.calls().is_empty());

        let missing_cancel = handle_request(r#"{"type":"cancel","id":"nope"}"#, &state, &backend);
        assert_eq!(missing_cancel["cancelled"], false);
    }

    #[test]
    fn valid_run_through_the_service_returns_results() {
        let state = SharedExecState::default();
        let backend = MockBackend::new();
        let result = handle_request(
            r#"{"type":"run","id":"svc-1","actions":[{"action":"move","x":7,"y":8}]}"#,
            &state,
            &backend,
        );
        assert_eq!(result["ok"], true);
        assert_eq!(result["id"], "svc-1");
        assert_eq!(backend.calls(), vec!["move:7,8"]);
        assert!(lock(&state.runs).get("svc-1").is_none());
    }
}
