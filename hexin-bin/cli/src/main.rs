//! Hexin — command line controller for the Hexin desktop.
//!
//! Commands are grouped by area:
//!   hexin shell run|restart|kill|reload|status|logs|qs|ipc
//!   hexin panel toggle|open|close|lock
//!   hexin desktop notify|audio|brightness|media|dnd|notifications|
//!                 gamemode|gamebar|caffeine|nightlight|screenshot|record|welcome
//!   hexin agent toggle|open|hide|settings|chat|new-chat|ask|approve|stop|
//!               test|provider|model|base-url|key|remove-custom-model|
//!               fastact serve|run|status|cancel
//!   hexin config settings|theme|wallpaper ...
//!   hexin system update|materialize|doctor|backup|restore|diagnostics|snapshot
//!   hexin completions <shell>
//!
//! The older top-level `update`, `materialize`, `doctor`, `backup` and
//! `restore` commands remain as compatibility aliases for installers and
//! existing scripts.

mod config_cmd;
mod controls;
mod fastact;
mod shell;
mod system;
mod util;

use clap::{CommandFactory, Parser, Subcommand};
use clap_complete::{Shell, generate};
use std::io;
use std::process::ExitCode;

use config_cmd::ConfigAction;
use controls::{AgentAction, DesktopAction, PanelAction};
use shell::ShellAction;
use system::{BackupArgs, DoctorArgs, MaterializeArgs, RestoreArgs, SystemAction, UpdateArgs};
use util::Result;

#[derive(Parser)]
#[command(
    name = "hexin",
    version,
    about = "Hexin: The AI Powered Hyprland + Quickshell Config",
    long_about = None,
    after_help = "Older top-level update, materialize, doctor, backup and restore still work as aliases"
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Manage the Hexin shell lifecycle, Quickshell passthrough, IPC and logs.
    Shell {
        #[command(subcommand)]
        action: ShellAction,
    },
    /// Toggle, open or close panels, and lock the session.
    Panel {
        #[command(subcommand)]
        action: PanelAction,
    },
    /// Desktop controls: notifications, audio, media, recording and welcome.
    Desktop {
        #[command(subcommand)]
        action: DesktopAction,
    },
    /// Control HexinAgent.
    Agent {
        #[command(subcommand)]
        action: AgentAction,
    },
    /// Inspect or change settings, theme and wallpaper.
    Config {
        #[command(subcommand)]
        action: ConfigAction,
    },
    /// System maintenance: update, materialize, doctor, backups and snapshots.
    System {
        #[command(subcommand)]
        action: SystemAction,
    },
    /// Generate shell completion scripts (bash, zsh, fish, elvish, powershell).
    Completions { shell: Shell },

    // ── Compatibility aliases used by installers and older docs ──
    #[command(hide = true)]
    Update(UpdateArgs),
    #[command(hide = true)]
    Materialize(MaterializeArgs),
    #[command(hide = true)]
    Doctor(DoctorArgs),
    #[command(hide = true)]
    Backup(BackupArgs),
    #[command(hide = true)]
    Restore(RestoreArgs),
}

fn dispatch(cmd: Commands) -> Result<ExitCode> {
    match cmd {
        Commands::Shell { action } => return shell::dispatch(action),
        Commands::Panel { action } => controls::dispatch_panel(action)?,
        Commands::Desktop { action } => controls::dispatch_desktop(action)?,
        Commands::Agent { action } => controls::dispatch_agent(action)?,
        Commands::Config { action } => config_cmd::dispatch(action)?,
        Commands::System { action } => system::dispatch(action)?,
        Commands::Completions { shell } => {
            use std::io::Write;
            let mut cmd = Cli::command();
            let mut buf = Vec::new();
            generate(shell, &mut cmd, "hexin", &mut buf);
            let _ = io::stdout().write_all(&buf);
        }
        Commands::Update(args) => system::dispatch(SystemAction::Update(args))?,
        Commands::Materialize(args) => system::dispatch(SystemAction::Materialize(args))?,
        Commands::Doctor(args) => system::dispatch(SystemAction::Doctor(args))?,
        Commands::Backup(args) => system::dispatch(SystemAction::Backup(args))?,
        Commands::Restore(args) => system::dispatch(SystemAction::Restore(args))?,
    }
    Ok(ExitCode::SUCCESS)
}

#[cfg(unix)]
fn restore_sigpipe() {
    // Rust ignores SIGPIPE by default, which makes `hexin ... | head` panic
    // when stdout closes early. Restore the normal Unix behaviour.
    unsafe extern "C" {
        fn signal(signal: i32, handler: usize) -> usize;
    }
    unsafe {
        signal(13, 0);
    }
}

#[cfg(not(unix))]
fn restore_sigpipe() {}

fn main() -> ExitCode {
    restore_sigpipe();
    match dispatch(Cli::parse().command) {
        Ok(code) => code,
        Err(error) => {
            eprintln!("{} {error}", util::red("error:"));
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Local;
    use std::fs;
    use std::io::{self, IsTerminal};
    use std::os::unix::fs::PermissionsExt;
    use std::path::Path;
    use std::path::PathBuf;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "hexin-test-{}-{name}-{}",
            std::process::id(),
            Local::now().timestamp_nanos_opt().unwrap_or_default()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn s(items: &[&str]) -> Vec<String> {
        items.iter().map(|i| (*i).to_string()).collect()
    }

    #[test]
    fn json_escape_handles_control_characters() {
        assert_eq!(util::json_escape("a\"b\\c\nd\te"), "a\\\"b\\\\c\\nd\\te");
        assert_eq!(util::json_escape("\u{1}"), "\\u0001");
    }

    #[test]
    fn backup_dirs_are_unique() {
        let root = scratch("unique");
        let first = system::create_backup_dir(&root).unwrap();
        let second = system::create_backup_dir(&root).unwrap();
        assert_ne!(first, second);
        assert!(first.is_dir() && second.is_dir());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn latest_backup_ignores_other_directories() {
        let root = scratch("latest");
        fs::create_dir_all(root.join("backup-2026-01-01_00-00-00")).unwrap();
        fs::create_dir_all(root.join("backup-2026-02-01_00-00-00")).unwrap();
        fs::create_dir_all(root.join("not-a-backup")).unwrap();

        let latest = system::find_latest_backup(&root).unwrap().unwrap();
        assert_eq!(latest, root.join("backup-2026-02-01_00-00-00"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn missing_backup_root_is_not_an_error() {
        let root = scratch("missing");
        fs::remove_dir_all(&root).unwrap();
        assert!(system::find_latest_backup(&root).unwrap().is_none());
    }

    #[test]
    fn executability_requires_the_exec_bit() {
        let dir = scratch("exec");
        let file = dir.join("tool");
        fs::write(&file, "#!/bin/sh\n").unwrap();
        fs::set_permissions(&file, fs::Permissions::from_mode(0o644)).unwrap();
        assert!(!util::is_executable_file(&file));

        fs::set_permissions(&file, fs::Permissions::from_mode(0o755)).unwrap();
        assert!(util::is_executable_file(&file));
        assert!(!util::is_executable_file(&dir));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn protected_files_are_kept_only_when_present() {
        let root = scratch("protected");
        let src = root.join("src");
        let dst = root.join("dst");
        fs::create_dir_all(src.join("hexin")).unwrap();
        fs::write(src.join("hexin/settings.json"), "shipped").unwrap();

        let mode = system::CopyMode {
            force: true,
            dry_run: false,
        };
        let mut stats = system::CopyStats::default();
        system::copy_tree(
            &src,
            &src,
            &dst,
            mode,
            util::PROTECTED_FILES,
            &[],
            &mut stats,
        )
        .unwrap();
        assert_eq!(
            fs::read_to_string(dst.join("hexin/settings.json")).unwrap(),
            "shipped"
        );
        assert_eq!(stats.written, 1);

        fs::write(dst.join("hexin/settings.json"), "user").unwrap();
        let mut stats = system::CopyStats::default();
        system::copy_tree(
            &src,
            &src,
            &dst,
            mode,
            util::PROTECTED_FILES,
            &[],
            &mut stats,
        )
        .unwrap();
        assert_eq!(
            fs::read_to_string(dst.join("hexin/settings.json")).unwrap(),
            "user"
        );
        assert_eq!(stats.kept, 1);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn skipped_top_level_tree_is_left_alone() {
        let root = scratch("skip-hypr");
        let src = root.join("src");
        let dst = root.join("dst");
        fs::create_dir_all(src.join("hypr/hexin")).unwrap();
        fs::create_dir_all(src.join("quickshell/hexin")).unwrap();
        fs::write(src.join("hypr/hexin/80-input.lua"), "shipped").unwrap();
        fs::write(src.join("quickshell/hexin/shell.qml"), "shipped").unwrap();

        let mode = system::CopyMode {
            force: true,
            dry_run: false,
        };
        let mut stats = system::CopyStats::default();
        system::copy_tree(
            &src,
            &src,
            &dst,
            mode,
            util::PROTECTED_FILES,
            &["hypr"],
            &mut stats,
        )
        .unwrap();

        assert!(!dst.join("hypr").exists());
        assert_eq!(
            fs::read_to_string(dst.join("quickshell/hexin/shell.qml")).unwrap(),
            "shipped"
        );
        assert_eq!(stats.written, 1);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn legacy_conf_is_moved_aside_without_clobbering() {
        let root = scratch("legacy");
        let hypr = root.join("hypr");
        fs::create_dir_all(&hypr).unwrap();
        fs::write(hypr.join("hyprland.conf"), "old").unwrap();
        fs::write(hypr.join("hyprland.conf.hexin-backup"), "older").unwrap();

        system::move_legacy_hyprland_conf(&root, false).unwrap();
        assert!(!hypr.join("hyprland.conf").exists());
        assert_eq!(
            fs::read_to_string(hypr.join("hyprland.conf.hexin-backup")).unwrap(),
            "older"
        );
        assert_eq!(
            fs::read_to_string(hypr.join("hyprland.conf.hexin-backup-1")).unwrap(),
            "old"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn dry_run_does_not_move_the_legacy_conf() {
        let root = scratch("legacy-dry");
        let hypr = root.join("hypr");
        fs::create_dir_all(&hypr).unwrap();
        fs::write(hypr.join("hyprland.conf"), "old").unwrap();

        system::move_legacy_hyprland_conf(&root, true).unwrap();
        assert!(hypr.join("hyprland.conf").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn existing_targets_detects_a_live_config() {
        let root = scratch("targets");
        let src = root.join("src");
        let dst = root.join("dst");
        fs::create_dir_all(src.join("hexin")).unwrap();
        fs::write(src.join("hexin/settings.json"), "{}").unwrap();

        assert!(!system::has_existing_targets(&src, &src, &dst).unwrap());
        fs::create_dir_all(dst.join("hexin")).unwrap();
        fs::write(dst.join("hexin/settings.json"), "{}").unwrap();
        assert!(system::has_existing_targets(&src, &src, &dst).unwrap());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn qs_args_inject_target_like_dms() {
        let user = shell::ShellTarget {
            dir: PathBuf::from("/home/tester/.config/quickshell/hexin"),
            use_config_name: true,
        };
        let pkg = shell::ShellTarget {
            dir: PathBuf::from("/usr/share/hexin/configs/quickshell/hexin"),
            use_config_name: false,
        };
        assert_eq!(shell::build_qs_args(&s(&[]), &user), s(&["-c", "hexin"]));
        assert_eq!(
            shell::build_qs_args(&s(&[]), &pkg),
            s(&["-p", "/usr/share/hexin/configs/quickshell/hexin"])
        );
        assert_eq!(
            shell::build_qs_args(&s(&["-d"]), &user),
            s(&["-c", "hexin", "-d"])
        );
        assert_eq!(
            shell::build_qs_args(&s(&["ipc", "call", "shell", "reload"]), &user),
            s(&["ipc", "-c", "hexin", "call", "shell", "reload"])
        );
        assert_eq!(
            shell::build_qs_args(&s(&["kill"]), &pkg),
            s(&["kill", "-p", "/usr/share/hexin/configs/quickshell/hexin"])
        );
        // Explicit target or standalone flags stay untouched.
        assert_eq!(
            shell::build_qs_args(&s(&["-p", "/tmp/dev"]), &user),
            s(&["-p", "/tmp/dev"])
        );
        assert_eq!(shell::build_qs_args(&s(&["--help"]), &user), s(&["--help"]));
        assert_eq!(shell::build_qs_args(&s(&["list"]), &user), s(&["list"]));
    }

    #[test]
    fn ipc_args_accept_shorthand_and_explicit_call() {
        let user = shell::ShellTarget {
            dir: PathBuf::from("/home/tester/.config/quickshell/hexin"),
            use_config_name: true,
        };
        let pkg = shell::ShellTarget {
            dir: PathBuf::from("/usr/share/hexin/configs/quickshell/hexin"),
            use_config_name: false,
        };
        assert_eq!(
            shell::build_ipc_args(&s(&[]), &user),
            s(&["ipc", "-c", "hexin", "show"])
        );
        assert_eq!(
            shell::build_ipc_args(&s(&["panels", "toggle", "control"]), &user),
            s(&["ipc", "-c", "hexin", "call", "panels", "toggle", "control"])
        );
        assert_eq!(
            shell::build_ipc_args(&s(&["call", "audio", "up"]), &pkg),
            s(&[
                "ipc",
                "-p",
                "/usr/share/hexin/configs/quickshell/hexin",
                "call",
                "audio",
                "up"
            ])
        );
    }

    #[test]
    fn settings_dot_path_and_value_parsing() {
        assert_eq!(config_cmd::parse_cli_value("true"), serde_json::json!(true));
        assert_eq!(config_cmd::parse_cli_value("42"), serde_json::json!(42));
        assert_eq!(config_cmd::parse_cli_value("0.75"), serde_json::json!(0.75));
        assert_eq!(
            config_cmd::parse_cli_value("islands"),
            serde_json::json!("islands")
        );

        let mut val = serde_json::json!({ "bar": { "style": "solid" } });
        assert_eq!(
            config_cmd::get_by_dot_path(&val, "bar.style"),
            Some(&serde_json::json!("solid"))
        );
        config_cmd::set_by_dot_path(&mut val, "bar.style", serde_json::json!("islands")).unwrap();
        config_cmd::set_by_dot_path(&mut val, "power.gameBoost", serde_json::json!(true)).unwrap();
        assert_eq!(
            config_cmd::get_by_dot_path(&val, "bar.style"),
            Some(&serde_json::json!("islands"))
        );
        assert_eq!(
            config_cmd::get_by_dot_path(&val, "power.gameBoost"),
            Some(&serde_json::json!(true))
        );
    }

    #[test]
    fn theme_preset_matching_handles_case_and_legacy() {
        assert_eq!(config_cmd::match_preset("tokyo night"), Some("Tokyo Night"));
        assert_eq!(config_cmd::match_preset("HEXIN"), Some("Hexin"));
        assert_eq!(config_cmd::match_preset("UnityOS"), Some("Hexin"));
        assert_eq!(config_cmd::match_preset("nonexistent"), None);
    }

    #[test]
    fn tilde_expansion_and_atomic_write() {
        let h = Path::new("/home/tester");
        assert_eq!(util::expand_tilde("~", h), PathBuf::from("/home/tester"));
        assert_eq!(
            util::expand_tilde("~/Pictures/a.png", h),
            PathBuf::from("/home/tester/Pictures/a.png")
        );
        assert_eq!(
            util::expand_tilde("/abs/path", h),
            PathBuf::from("/abs/path")
        );

        let dir = scratch("atomic");
        let target = dir.join("settings.json");
        util::atomic_write(&target, b"{\"ok\":true}\n").unwrap();
        assert_eq!(fs::read_to_string(&target).unwrap(), "{\"ok\":true}\n");
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn existing_hypr_is_kept_without_a_terminal_and_missing_hypr_is_created() {
        let root = scratch("confirm-hypr");
        assert!(system::confirm_hypr_materialize(&root, false).unwrap());
        assert!(system::confirm_hypr_materialize(&root, true).unwrap());

        fs::create_dir_all(root.join("hypr")).unwrap();
        if !io::stdin().is_terminal() {
            assert!(!system::confirm_hypr_materialize(&root, false).unwrap());
        }
        assert!(!system::confirm_hypr_materialize(&root, true).unwrap());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn shell_run_detaches_by_default_and_keeps_compat_flags() {
        let default = Cli::try_parse_from(["hexin", "shell", "run"]).unwrap();
        match default.command {
            Commands::Shell {
                action:
                    ShellAction::Run {
                        foreground, daemon, ..
                    },
            } => {
                assert!(!foreground);
                assert!(!daemon);
            }
            _ => panic!("expected shell run"),
        }

        let legacy_daemon = Cli::try_parse_from(["hexin", "shell", "run", "--daemon"]).unwrap();
        match legacy_daemon.command {
            Commands::Shell {
                action:
                    ShellAction::Run {
                        foreground, daemon, ..
                    },
            } => {
                assert!(!foreground);
                assert!(daemon);
            }
            _ => panic!("expected shell run --daemon"),
        }

        let foreground = Cli::try_parse_from(["hexin", "shell", "run", "--foreground"]).unwrap();
        match foreground.command {
            Commands::Shell {
                action: ShellAction::Run { foreground, .. },
            } => assert!(foreground),
            _ => panic!("expected shell run --foreground"),
        }

        assert!(
            Cli::try_parse_from(["hexin", "shell", "run", "--daemon", "--foreground"]).is_err()
        );
    }

    #[test]
    fn grouped_commands_and_compat_aliases_parse() {
        assert!(Cli::try_parse_from(["hexin", "shell", "status", "--json"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "panel", "toggle", "control"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "desktop", "audio", "mic-mute"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "agent", "approve", "call-1", "true"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "agent", "fastact", "status"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "agent", "fastact", "serve"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "config", "theme", "set", "tokyo", "night"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "system", "materialize", "--dry-run"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "materialize", "--dry-run"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "restore", "--list"]).is_ok());
        assert!(Cli::try_parse_from(["hexin", "system", "snapshot", "list"]).is_ok());
    }

    #[test]
    fn cli_definition_is_valid() {
        Cli::command().debug_assert();
    }
}
