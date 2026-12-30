use clap::Subcommand;
use std::collections::VecDeque;
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

use crate::util::{
    APP, Result, SHELL_CONFIG, atomic_write, backups_root, bin_in_path, cyan, dim, green,
    json_escape, packaged_shell_dir, red, resolve_shell_dir, settings_path, shell_log_path,
    state_root, user_shell_dir, yellow,
};

/// Known Hexin IPC endpoints (matches `shell.qml`).
pub const IPC_SPEC: &[(&str, &str)] = &[
    ("panels", "toggle <name> | open <name> | close"),
    ("settings", "toggle | open"),
    ("systemerrors", "fix <id> | refresh"),
    ("welcome", "open | close | dismiss | reset"),
    ("audio", "up | down | mute | micMute"),
    ("brightness", "up | down"),
    ("notifications", "toggleDnd | clear"),
    ("media", "playPause | next | previous"),
    (
        "shell",
        "toggle <panel> | open <panel> | close | lock | reload | resetSettings",
    ),
    (
        "actions",
        "notify <title> <body> | gameMode | gameBar | screenshot | caffeine | nightLight",
    ),
    (
        "hexinagent",
        "toggle | open | hide | settings | chat | newChat | ask <text> | approve <id> <bool> | stop | setKey <provider> <key> | setProvider <p> | setModel <m> | setBaseUrl <url> | testConnection | removeCustomModel <m>",
    ),
    ("recorder", "fullscreen | region | stop | toggle"),
];

/// The Quickshell config target used for launch, IPC, reload and stop.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ShellTarget {
    pub dir: PathBuf,
    pub use_config_name: bool,
}

impl ShellTarget {
    pub fn selector_args(&self) -> Vec<String> {
        if self.use_config_name {
            vec!["-c".to_string(), SHELL_CONFIG.to_string()]
        } else {
            vec!["-p".to_string(), self.dir.to_string_lossy().into_owned()]
        }
    }

    fn config_path(&self) -> PathBuf {
        if self.dir.is_file() {
            self.dir.clone()
        } else {
            self.dir.join("shell.qml")
        }
    }
}

fn shell_selection_path() -> Result<PathBuf> {
    Ok(state_root()?.join(APP).join("shell-path"))
}

fn read_shell_selection(path: &Path) -> Option<PathBuf> {
    let raw = fs::read_to_string(path).ok()?;
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(PathBuf::from(trimmed))
    }
}

fn write_shell_selection(path: &Path, dir: &Path) -> Result<()> {
    let canonical = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let mut text = canonical.to_string_lossy().into_owned();
    text.push('\n');
    atomic_write(path, text.as_bytes())
}

fn remember_shell_target(target: &ShellTarget) -> Result<()> {
    let path = shell_selection_path()?;
    if target.use_config_name {
        if path.exists() {
            let _ = fs::remove_file(path);
        }
        return Ok(());
    }
    write_shell_selection(&path, &target.dir)
}

fn saved_shell_target() -> Option<ShellTarget> {
    let file = shell_selection_path().ok()?;
    let saved = read_shell_selection(&file)?;
    if saved.join("shell.qml").is_file() {
        let dir = fs::canonicalize(&saved).unwrap_or(saved);
        Some(ShellTarget {
            dir,
            use_config_name: false,
        })
    } else {
        let _ = fs::remove_file(file);
        None
    }
}

/// Resolve the shell target for a command. An explicit `--path` wins; otherwise
/// a path remembered by an earlier `run --path`/`restart --path` is reused
/// before falling back to ~/.config or the packaged config.
pub fn resolve_shell_target(explicit: Option<&Path>) -> Result<ShellTarget> {
    if let Some(dir) = explicit {
        let (dir, use_config_name) = resolve_shell_dir(Some(dir))?;
        let dir = fs::canonicalize(&dir).unwrap_or(dir);
        return Ok(ShellTarget {
            dir,
            use_config_name,
        });
    }
    if let Some(saved) = saved_shell_target() {
        return Ok(saved);
    }
    let (dir, use_config_name) = resolve_shell_dir(None)?;
    Ok(ShellTarget {
        dir,
        use_config_name,
    })
}

fn fallback_shell_target() -> ShellTarget {
    if let Ok(user) = user_shell_dir()
        && user.join("shell.qml").is_file()
    {
        return ShellTarget {
            dir: user,
            use_config_name: true,
        };
    }
    ShellTarget {
        dir: packaged_shell_dir(),
        use_config_name: false,
    }
}

/// The selected target for ordinary commands (never fails).
pub fn active_shell_target_or_fallback() -> ShellTarget {
    resolve_shell_target(None).unwrap_or_else(|_| fallback_shell_target())
}

/// Shell lifecycle, Quickshell passthrough, IPC and logs.
#[derive(Subcommand)]
pub enum ShellAction {
    /// Launch the Hexin Quickshell desktop detached in the background.
    Run {
        /// Load shell from this directory instead of ~/.config/quickshell/hexin.
        #[arg(long)]
        path: Option<PathBuf>,
        /// Keep the shell attached to this terminal (foreground) instead of detaching.
        #[arg(short, long)]
        foreground: bool,
        /// Compatibility alias: detached is now the default.
        #[arg(short = 'd', long, hide = true, conflicts_with = "foreground")]
        daemon: bool,
        /// Stop any already-running Hexin shell instance first.
        #[arg(long)]
        replace: bool,
    },
    /// Restart the running Hexin shell in the background.
    Restart {
        /// Load shell from this directory instead of ~/.config/quickshell/hexin.
        #[arg(long)]
        path: Option<PathBuf>,
    },
    /// Stop the running Hexin shell.
    Kill,
    /// Reload the running Hexin shell over IPC (starts it if stopped).
    Reload {
        /// Fail instead of starting the shell when it is not running.
        #[arg(long)]
        no_start: bool,
    },
    /// Show Hexin shell, Quickshell, Hyprland, theme, and backup status.
    Status {
        /// Print machine-readable JSON output.
        #[arg(long)]
        json: bool,
    },
    /// View, follow, or clear the Hexin shell log.
    Logs {
        /// Number of trailing lines to display.
        #[arg(short = 'n', long, default_value_t = 50)]
        lines: usize,
        /// Stream new log lines as they arrive.
        #[arg(short, long)]
        follow: bool,
        /// Truncate the log file.
        #[arg(long)]
        clear: bool,
    },
    /// Run Quickshell (`qs`) with Hexin's config selected automatically.
    #[command(disable_help_flag = true)]
    Qs {
        /// Arguments forwarded directly to `qs`.
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Inspect or call Hexin shell IPC endpoints.
    Ipc {
        /// `list`, `call <target> <method> [args..]`, or `<target> <method> [args..]`.
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
}

pub fn dispatch(action: ShellAction) -> Result<ExitCode> {
    match action {
        ShellAction::Run {
            path,
            foreground,
            daemon,
            replace,
        } => {
            debug_assert!(!(daemon && foreground));
            cmd_run(path.as_deref(), foreground, replace)?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Restart { path } => {
            cmd_restart(path.as_deref())?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Kill => {
            cmd_kill()?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Reload { no_start } => {
            cmd_reload(no_start)?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Status { json } => {
            cmd_status(json)?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Logs {
            lines,
            follow,
            clear,
        } => {
            cmd_logs(lines, follow, clear)?;
            Ok(ExitCode::SUCCESS)
        }
        ShellAction::Qs { args } => cmd_qs(&args),
        ShellAction::Ipc { args } => cmd_ipc(&args),
    }
}

/// Build the argv passed to `qs` for `hexin shell qs ...`.
/// Keeps explicit `-c`/`--config`/`-p`/`--path` and standalone flags (`--help`,
/// `--version`, `list`) untouched; otherwise selects the resolved target.
pub fn build_qs_args(args: &[String], target: &ShellTarget) -> Vec<String> {
    let has_target = args
        .iter()
        .any(|a| matches!(a.as_str(), "-c" | "--config" | "-p" | "--path"));
    if has_target {
        return args.to_vec();
    }

    let target_args = target.selector_args();
    if args.is_empty() {
        return target_args;
    }

    let first = args[0].as_str();
    if matches!(
        first,
        "-h" | "--help" | "-V" | "--version" | "list" | "help" | "version"
    ) {
        return args.to_vec();
    }

    let mut out = Vec::with_capacity(args.len() + target_args.len());
    if matches!(first, "ipc" | "kill" | "log" | "msg") {
        out.push(args[0].clone());
        out.extend(target_args);
        out.extend_from_slice(&args[1..]);
    } else {
        out.extend(target_args);
        out.extend_from_slice(args);
    }
    out
}

/// Normalize `hexin shell ipc ...` args into `qs ipc <target> ...`.
pub fn build_ipc_args(args: &[String], target: &ShellTarget) -> Vec<String> {
    let mut out = vec!["ipc".to_string()];
    out.extend(target.selector_args());

    if args.is_empty() {
        out.push("show".to_string());
        return out;
    }

    let first = args[0].as_str();
    if matches!(first, "call" | "show" | "list" | "prop" | "wait") {
        out.extend_from_slice(args);
    } else {
        out.push("call".to_string());
        out.extend_from_slice(args);
    }
    out
}

fn ensure_qs() -> Result<()> {
    if !bin_in_path("qs") {
        return Err("`qs` (quickshell) not found in PATH".into());
    }
    Ok(())
}

/// Forward an arbitrary `hexin shell qs ...` command directly to Quickshell.
pub fn cmd_qs(args: &[String]) -> Result<ExitCode> {
    ensure_qs()?;
    let target = active_shell_target_or_fallback();
    let final_args = build_qs_args(args, &target);

    let status = Command::new("qs")
        .args(&final_args)
        .stdin(Stdio::inherit())
        .stdout(Stdio::inherit())
        .stderr(Stdio::inherit())
        .status()
        .map_err(|error| format!("could not run `qs`: {error}"))?;
    Ok(ExitCode::from(status.code().unwrap_or(1) as u8))
}

fn call_ipc(
    target: &ShellTarget,
    ipc_target: &str,
    method: &str,
    extra: &[&str],
    quiet: bool,
) -> Result<()> {
    ensure_qs()?;
    let mut args = vec!["ipc".to_string()];
    args.extend(target.selector_args());
    args.push("call".to_string());
    args.push(ipc_target.to_string());
    args.push(method.to_string());
    for a in extra {
        args.push((*a).to_string());
    }

    let mut command = Command::new("qs");
    command.args(&args);
    if quiet {
        command.stdout(Stdio::null()).stderr(Stdio::null());
    }
    let status = command
        .status()
        .map_err(|error| format!("could not run `qs ipc`: {error}"))?;
    if !status.success() {
        return Err(format!(
            "IPC call `{ipc_target} {method}` failed ({status}); is the Hexin shell running?"
        )
        .into());
    }
    Ok(())
}

/// Run an IPC call against the selected Hexin shell and return stdout/exit cleanly.
pub fn ipc_call(target: &str, method: &str, extra: &[&str]) -> Result<()> {
    let shell_target = resolve_shell_target(None)?;
    call_ipc(&shell_target, target, method, extra, false)
}

/// Ask the running shell to reset settings through Config.resetAll(), which
/// blocks its pending writes and reloads itself with defaults afterwards.
pub fn reset_settings_over_ipc(target: &ShellTarget) -> bool {
    call_ipc(target, "shell", "resetSettings", &[], true).is_ok()
}

pub fn cmd_ipc(args: &[String]) -> Result<ExitCode> {
    if args.is_empty() || matches!(args[0].as_str(), "list" | "help") {
        println!("{}", cyan("Hexin shell IPC targets:"));
        for (target, methods) in IPC_SPEC {
            let padded = format!("{target:<15}");
            println!("  {} {methods}", green(&padded));
        }
        println!(
            "\n{}",
            dim(
                "Usage: hexin shell ipc <target> <method> [args...]   (or `hexin shell ipc call ...`)"
            )
        );
        if shell_running() {
            println!();
            let _ = cmd_qs(&["ipc".to_string(), "show".to_string()]);
        }
        return Ok(ExitCode::SUCCESS);
    }

    ensure_qs()?;
    let shell_target = active_shell_target_or_fallback();
    let final_args = build_ipc_args(args, &shell_target);

    let status = Command::new("qs")
        .args(&final_args)
        .stdin(Stdio::inherit())
        .stdout(Stdio::inherit())
        .stderr(Stdio::inherit())
        .status()
        .map_err(|error| format!("could not run `qs ipc`: {error}"))?;
    Ok(ExitCode::from(status.code().unwrap_or(1) as u8))
}

/// Start the Hexin shell detached so closing the terminal does not kill it.
/// Pass `foreground = true` to keep `qs` attached to the current terminal.
pub fn cmd_run(path: Option<&Path>, foreground: bool, replace: bool) -> Result<()> {
    ensure_qs()?;
    let previous = resolve_shell_target(None).ok();
    let target = resolve_shell_target(path)?;
    if path.is_some() {
        remember_shell_target(&target)?;
    }
    let qs_args = target.selector_args();

    if replace {
        if let Some(previous) = &previous
            && previous != &target
        {
            kill_target_quiet(previous);
        }
        kill_target_quiet(&target);
    } else if path.is_none() && target_running(&target) {
        println!("Hexin shell is already running (pass --replace to restart).");
        return Ok(());
    }

    if !foreground {
        spawn_detached(&qs_args)?;
        let log_path = shell_log_path()?;
        println!(
            "{} Hexin shell started in background ({})",
            green("OK"),
            target.dir.display()
        );
        println!("  Log: {}", log_path.display());
        return Ok(());
    }

    println!(
        "{} Launching Hexin shell in the foreground from {}…",
        green("=>"),
        target.dir.display()
    );
    let status = Command::new("qs")
        .args(&qs_args)
        .stdin(Stdio::inherit())
        .stdout(Stdio::inherit())
        .stderr(Stdio::inherit())
        .status()
        .map_err(|error| format!("could not run `qs`: {error}"))?;
    if !status.success() {
        return Err(format!("`qs` exited with status {status}").into());
    }
    Ok(())
}

pub fn cmd_restart(path: Option<&Path>) -> Result<()> {
    ensure_qs()?;
    let previous = resolve_shell_target(None).ok();
    let target = resolve_shell_target(path)?;
    if path.is_some() {
        remember_shell_target(&target)?;
    }
    if let Some(previous) = &previous
        && previous != &target
    {
        kill_target_quiet(previous);
    }
    kill_target_quiet(&target);
    spawn_detached(&target.selector_args())?;
    println!(
        "{} Restarted Hexin shell ({})",
        green("OK"),
        target.dir.display()
    );
    Ok(())
}

pub fn cmd_kill() -> Result<()> {
    ensure_qs()?;
    let target = active_shell_target_or_fallback();
    let mut args = vec!["kill".to_string()];
    args.extend(target.selector_args());
    let status = Command::new("qs")
        .args(&args)
        .status()
        .map_err(|error| format!("could not run `qs kill`: {error}"))?;
    if status.success() {
        println!("{} Stopped Hexin shell.", green("OK"));
    } else {
        println!("{} Hexin shell was not running.", yellow("WARN"));
    }
    Ok(())
}

pub fn cmd_reload(no_start: bool) -> Result<()> {
    if shell_reload() {
        println!("{} Reloaded Hexin shell.", green("OK"));
        return Ok(());
    }
    if no_start {
        return Err("Hexin shell is not running".into());
    }
    start_shell()?;
    println!("{} Started Hexin shell.", green("OK"));
    Ok(())
}

pub fn shell_reload() -> bool {
    let target = active_shell_target_or_fallback();
    let mut args = vec!["ipc".to_string()];
    args.extend(target.selector_args());
    args.extend(["call", "shell", "reload"].iter().map(|s| (*s).to_string()));
    Command::new("qs")
        .args(args)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|status| status.success())
        .unwrap_or(false)
}

pub fn kill_target_quiet(target: &ShellTarget) {
    let mut args = vec!["kill".to_string()];
    args.extend(target.selector_args());
    let _ = Command::new("qs")
        .args(args)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

pub fn kill_shell_quiet() {
    kill_target_quiet(&active_shell_target_or_fallback());
}

pub fn start_target(target: &ShellTarget) -> Result<()> {
    spawn_detached(&target.selector_args())
}

pub fn start_shell() -> Result<()> {
    let target = resolve_shell_target(None)?;
    kill_target_quiet(&target);
    start_target(&target)
}

fn spawn_detached(qs_args: &[String]) -> Result<()> {
    let log_path = shell_log_path()?;
    if let Some(parent) = log_path.parent() {
        fs::create_dir_all(parent)?;
    }
    let stdout = OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)?;
    let stderr = stdout.try_clone()?;

    let mut command = if bin_in_path("setsid") {
        let mut c = Command::new("setsid");
        c.args(["-f", "qs"]);
        c
    } else {
        Command::new("qs")
    };
    command
        .args(qs_args)
        .stdin(Stdio::null())
        .stdout(stdout)
        .stderr(stderr)
        .spawn()
        .map_err(|error| format!("could not launch `qs`: {error}"))?;
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct RunningInstance {
    pid: Option<String>,
    config_path: PathBuf,
}

fn parse_qs_list(text: &str) -> Vec<RunningInstance> {
    let mut instances = Vec::new();
    let mut current: Option<(Option<String>, Option<PathBuf>)> = None;
    let flush = |current: &mut Option<(Option<String>, Option<PathBuf>)>,
                 instances: &mut Vec<RunningInstance>| {
        if let Some((pid, Some(config_path))) = current.take() {
            instances.push(RunningInstance { pid, config_path });
        }
    };

    for line in text.lines() {
        let line = line.trim();
        if line.starts_with("Instance ") {
            flush(&mut current, &mut instances);
            current = Some((None, None));
        } else if let Some(rest) = line.strip_prefix("Process ID:")
            && let Some((pid, _)) = current.as_mut()
        {
            let value = rest.trim();
            if !value.is_empty() {
                *pid = Some(value.to_string());
            }
        } else if let Some(rest) = line.strip_prefix("Config path:")
            && let Some((_, path)) = current.as_mut()
        {
            let value = rest.trim();
            if !value.is_empty() {
                *path = Some(PathBuf::from(value));
            }
        }
    }
    flush(&mut current, &mut instances);
    instances
}

fn same_path(a: &Path, b: &Path) -> bool {
    let normalize = |path: &Path| fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    normalize(a) == normalize(b)
}

fn instance_matches(instance: &RunningInstance, target: &ShellTarget) -> bool {
    same_path(&instance.config_path, &target.config_path())
        || same_path(&instance.config_path, &target.dir)
}

fn matching_instances(target: &ShellTarget) -> Vec<RunningInstance> {
    Command::new("qs")
        .args(["list", "--all"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| {
            parse_qs_list(&String::from_utf8_lossy(&o.stdout))
                .into_iter()
                .filter(|instance| instance_matches(instance, target))
                .collect()
        })
        .unwrap_or_default()
}

pub fn target_running(target: &ShellTarget) -> bool {
    !matching_instances(target).is_empty()
}

pub fn shell_running() -> bool {
    target_running(&active_shell_target_or_fallback())
}

fn qs_version() -> String {
    Command::new("qs")
        .arg("--version")
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "unavailable".to_string())
}

fn shell_pids(target: &ShellTarget) -> Vec<String> {
    matching_instances(target)
        .into_iter()
        .filter_map(|instance| instance.pid)
        .collect()
}

pub fn cmd_status(json: bool) -> Result<()> {
    let target = active_shell_target_or_fallback();
    let running = target_running(&target);
    let pids = if running {
        shell_pids(&target)
    } else {
        Vec::new()
    };
    let qs_ver = qs_version();
    let shell_dir = resolve_shell_target(None)
        .map(|target| target.dir.to_string_lossy().into_owned())
        .unwrap_or_else(|_| "missing".to_string());
    let hypr_active = std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE")
        .map(|v| !v.is_empty())
        .unwrap_or(false);
    let niri_active = std::env::var_os("NIRI_SOCKET")
        .map(|v| !v.is_empty())
        .unwrap_or(false);
    let log_path = shell_log_path()?;
    let cfg_path = settings_path()?;
    let (preset, wall_type) = read_theme_summary(&cfg_path);
    let latest_backup = backups_root()
        .ok()
        .and_then(|r| crate::system::find_latest_backup(&r).ok().flatten())
        .map(|p| p.to_string_lossy().into_owned());

    if json {
        let pid_json: Vec<String> = pids
            .iter()
            .map(|p| format!("\"{}\"", json_escape(p)))
            .collect();
        let backup_json = latest_backup
            .as_deref()
            .map(|b| format!("\"{}\"", json_escape(b)))
            .unwrap_or_else(|| "null".to_string());
        println!(
            "{{\n  \"version\": \"{}\",\n  \"quickshell\": \"{}\",\n  \"running\": {running},\n  \"pids\": [{}],\n  \"shell_dir\": \"{}\",\n  \"hyprland_session\": {hypr_active},\n  \"niri_session\": {niri_active},\n  \"preset\": \"{}\",\n  \"wallpaper_type\": \"{}\",\n  \"settings_path\": \"{}\",\n  \"log_path\": \"{}\",\n  \"latest_backup\": {backup_json}\n}}",
            json_escape(env!("CARGO_PKG_VERSION")),
            json_escape(&qs_ver),
            pid_json.join(", "),
            json_escape(&shell_dir),
            json_escape(&preset),
            json_escape(&wall_type),
            json_escape(&cfg_path.to_string_lossy()),
            json_escape(&log_path.to_string_lossy()),
        );
        return Ok(());
    }

    println!("{} {}", cyan("Hexin"), env!("CARGO_PKG_VERSION"));
    println!("  Quickshell:   {qs_ver}");
    println!(
        "  Shell:        {}{}",
        if running {
            green("running")
        } else {
            red("stopped")
        },
        if pids.is_empty() {
            String::new()
        } else {
            format!(" (pid {})", pids.join(", "))
        }
    );
    println!("  Shell dir:    {shell_dir}");
    println!(
        "  Hyprland:     {}",
        if hypr_active {
            green("active session")
        } else {
            yellow("not in session")
        }
    );
    println!(
        "  Niri:         {}",
        if niri_active {
            green("active session")
        } else {
            yellow("not in session")
        }
    );
    println!("  Theme preset: {preset}");
    println!("  Wallpaper:    {wall_type}");
    println!("  Settings:     {}", cfg_path.display());
    println!("  Shell log:    {}", log_path.display());
    println!(
        "  Latest bkp:   {}",
        latest_backup.as_deref().unwrap_or("none")
    );
    Ok(())
}

fn read_theme_summary(path: &Path) -> (String, String) {
    let Ok(raw) = fs::read_to_string(path) else {
        return ("unknown".to_string(), "unknown".to_string());
    };
    let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return ("invalid json".to_string(), "unknown".to_string());
    };
    let preset = val
        .pointer("/appearance/preset")
        .and_then(|v| v.as_str())
        .unwrap_or("Hexin")
        .to_string();
    let wall = val
        .pointer("/wallpaper/type")
        .and_then(|v| v.as_str())
        .unwrap_or("default")
        .to_string();
    (preset, wall)
}

pub fn cmd_logs(lines: usize, follow: bool, clear: bool) -> Result<()> {
    let log_path: PathBuf = shell_log_path()?;
    if clear {
        if let Some(parent) = log_path.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&log_path, "")?;
        println!("{} Cleared {}", green("OK"), log_path.display());
        return Ok(());
    }

    if !log_path.is_file() {
        println!("No shell log yet at {}", log_path.display());
        return Ok(());
    }

    if follow && bin_in_path("tail") {
        let status = Command::new("tail")
            .args(["-n", &lines.to_string(), "-f"])
            .arg(&log_path)
            .status()
            .map_err(|error| format!("could not run `tail`: {error}"))?;
        if !status.success() {
            return Err(format!("`tail` exited with {status}").into());
        }
        return Ok(());
    }

    let file = fs::File::open(&log_path)?;
    for line in tail_lines(BufReader::new(file), lines) {
        println!("{line}");
    }
    Ok(())
}

fn tail_lines<R: BufRead>(reader: R, lines: usize) -> Vec<String> {
    if lines == 0 {
        return Vec::new();
    }
    let mut kept: VecDeque<String> = VecDeque::new();
    for line in reader.lines().map_while(|line| line.ok()) {
        if kept.len() == lines {
            kept.pop_front();
        }
        kept.push_back(line);
    }
    kept.into_iter().collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn target_selector_args_match_launch_mode() {
        let user = ShellTarget {
            dir: PathBuf::from("/home/tester/.config/quickshell/hexin"),
            use_config_name: true,
        };
        assert_eq!(user.selector_args(), vec!["-c", "hexin"]);

        let checkout = ShellTarget {
            dir: PathBuf::from("/tmp/checkout"),
            use_config_name: false,
        };
        assert_eq!(checkout.selector_args(), vec!["-p", "/tmp/checkout"]);
    }

    #[test]
    fn qs_list_parser_identifies_selected_checkout() {
        let text = "Instance n01krofqt:\n\
  Process ID: 1319\n\
  Shell ID: 73bc44d33767d777a3b8b30d491ed783\n\
  Config path: /home/tester/.config/quickshell/hexin/shell.qml\n\
  Display connection: wayland/wayland-1\n\
Instance n02checkout:\n\
  Process ID: 2420\n\
  Shell ID: 11112222333344445555666677778888\n\
  Config path: /tmp/checkout/shell.qml\n\
  Display connection: wayland/wayland-1\n";
        let instances = parse_qs_list(text);
        assert_eq!(instances.len(), 2);
        assert_eq!(instances[0].pid.as_deref(), Some("1319"));
        assert_eq!(instances[1].pid.as_deref(), Some("2420"));

        let checkout = ShellTarget {
            dir: PathBuf::from("/tmp/checkout"),
            use_config_name: false,
        };
        let user = ShellTarget {
            dir: PathBuf::from("/home/tester/.config/quickshell/hexin"),
            use_config_name: true,
        };
        assert!(instance_matches(&instances[1], &checkout));
        assert!(!instance_matches(&instances[0], &checkout));
        assert!(instance_matches(&instances[0], &user));
    }

    #[test]
    fn tail_lines_keeps_only_requested_number_of_lines() {
        let input = "one\ntwo\nthree\nfour\nfive\n";
        assert_eq!(
            tail_lines(Cursor::new(input), 2),
            vec!["four".to_string(), "five".to_string()]
        );
        assert_eq!(tail_lines(Cursor::new(input), 99).len(), 5);
        assert!(tail_lines(Cursor::new(input), 0).is_empty());
    }

    #[test]
    fn saved_shell_selection_round_trips() {
        let root = std::env::temp_dir().join(format!(
            "hexin-shell-selection-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let checkout = root.join("checkout");
        fs::create_dir_all(&checkout).unwrap();
        fs::write(checkout.join("shell.qml"), "// test").unwrap();
        let selection = root.join("state/shell-path");
        write_shell_selection(&selection, &checkout).unwrap();
        let saved = read_shell_selection(&selection).unwrap();
        assert_eq!(saved, fs::canonicalize(&checkout).unwrap());
        fs::remove_dir_all(root).unwrap();
    }
}
