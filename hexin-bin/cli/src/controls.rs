use clap::Subcommand;

use crate::fastact;
use crate::shell::ipc_call;
use crate::util::Result;

// ───────────────────────────── panels ─────────────────────────────

#[derive(Subcommand)]
pub enum PanelAction {
    /// Toggle a panel (control, launcher, spotlight, clipboard, wallpaper, keybinds, gamebar, music, settings, agent, ...).
    Toggle { panel: String },
    /// Open a panel or window.
    Open { panel: String },
    /// Close the currently open panel.
    Close,
    /// Lock the session using Hexin's lock screen.
    Lock,
}

// ───────────────────────────── desktop controls ─────────────────────────────

#[derive(Subcommand)]
pub enum AudioAction {
    /// Increase output volume by 5%.
    Up,
    /// Decrease output volume by 5%.
    Down,
    /// Toggle speaker mute.
    Mute,
    /// Toggle microphone mute.
    #[command(name = "mic-mute", alias = "micMute")]
    MicMute,
}

#[derive(Subcommand)]
pub enum BrightnessAction {
    /// Increase screen brightness by 5%.
    Up,
    /// Decrease screen brightness by 5%.
    Down,
}

#[derive(Subcommand)]
pub enum MediaAction {
    /// Toggle play/pause on the active MPRIS player.
    #[command(name = "play-pause", alias = "playPause")]
    PlayPause,
    /// Skip to the next track.
    Next,
    /// Return to the previous track.
    Previous,
}

#[derive(Subcommand)]
pub enum NotificationAction {
    /// Toggle Do Not Disturb.
    Dnd,
    /// Clear all stored notifications.
    Clear,
}

#[derive(Subcommand)]
pub enum RecordAction {
    /// Start recording a selected region.
    Region,
    /// Start recording the full screen.
    Fullscreen,
    /// Stop an active recording.
    Stop,
    /// Toggle recording using the configured default mode.
    Toggle,
}

#[derive(Subcommand)]
pub enum WelcomeAction {
    Open,
    Close,
    Dismiss,
    Reset,
}

#[derive(Subcommand)]
pub enum DesktopAction {
    /// Send a desktop notification through the Hexin shell.
    Notify { title: String, body: Option<String> },
    /// Control output volume and microphone mute.
    Audio {
        #[command(subcommand)]
        action: AudioAction,
    },
    /// Control screen backlight brightness.
    Brightness {
        #[command(subcommand)]
        action: BrightnessAction,
    },
    /// Control active MPRIS media playback.
    Media {
        #[command(subcommand)]
        action: MediaAction,
    },
    /// Manage notifications: toggle Do Not Disturb or clear all.
    Notifications {
        #[command(subcommand)]
        action: NotificationAction,
    },
    /// Toggle Game Mode.
    Gamemode,
    /// Toggle the Game Bar telemetry overlay.
    Gamebar,
    /// Toggle Caffeine (keep screen/system awake).
    Caffeine,
    /// Toggle Night Light (hyprsunset).
    Nightlight,
    /// Capture a screenshot through the Hexin shell.
    Screenshot,
    /// Control screen recording.
    Record {
        #[command(subcommand)]
        action: RecordAction,
    },
    /// Control the first-run welcome tour.
    Welcome {
        #[command(subcommand)]
        action: WelcomeAction,
    },
}

// ───────────────────────────── HexinAgent ─────────────────────────────

#[derive(Subcommand)]
pub enum AgentAction {
    /// Toggle the HexinAgent window.
    Toggle,
    /// Open the HexinAgent window.
    Open,
    /// Hide the HexinAgent window.
    Hide,
    /// Open HexinAgent settings.
    Settings,
    /// Open the chat view.
    Chat,
    /// Start a new chat conversation.
    #[command(name = "new-chat", alias = "newChat")]
    NewChat,
    /// Send a prompt directly to HexinAgent.
    Ask { prompt: Vec<String> },
    /// Approve or deny a pending tool call by call id.
    Approve {
        call_id: String,
        #[arg(action = clap::ArgAction::Set, value_name = "true|false")]
        approved: bool,
    },
    /// Stop the current agent generation.
    Stop,
    /// Test the configured provider connection.
    Test,
    /// Switch the active AI provider.
    Provider { name: String },
    /// Switch the active model name.
    Model { name: String },
    /// Set a custom OpenAI-compatible base URL.
    #[command(name = "base-url", alias = "baseUrl")]
    BaseUrl { url: String },
    /// Set an API key for a provider.
    Key { provider: String, key: String },
    /// Remove a custom model from the provider list.
    #[command(name = "remove-custom-model", alias = "removeCustomModel")]
    RemoveCustomModel { model: String },
    /// FastAct batch desktop automation engine (service, run, status, cancel).
    Fastact {
        #[command(subcommand)]
        action: fastact::FastactAction,
    },
}

// ───────────────────────────── dispatch ─────────────────────────────

pub fn dispatch_panel(action: PanelAction) -> Result<()> {
    match action {
        PanelAction::Toggle { panel } => cmd_panel("toggle", &panel),
        PanelAction::Open { panel } => cmd_panel("open", &panel),
        PanelAction::Close => cmd_close(),
        PanelAction::Lock => cmd_lock(),
    }
}

pub fn dispatch_desktop(action: DesktopAction) -> Result<()> {
    match action {
        DesktopAction::Notify { title, body } => cmd_notify(&title, body.as_deref()),
        DesktopAction::Audio { action } => cmd_audio(action),
        DesktopAction::Brightness { action } => cmd_brightness(action),
        DesktopAction::Media { action } => cmd_media(action),
        DesktopAction::Notifications { action } => cmd_notifications(action),
        DesktopAction::Gamemode => ipc_call("actions", "gameMode", &[]),
        DesktopAction::Gamebar => ipc_call("actions", "gameBar", &[]),
        DesktopAction::Caffeine => ipc_call("actions", "caffeine", &[]),
        DesktopAction::Nightlight => ipc_call("actions", "nightLight", &[]),
        DesktopAction::Screenshot => ipc_call("actions", "screenshot", &[]),
        DesktopAction::Record { action } => cmd_record(action),
        DesktopAction::Welcome { action } => cmd_welcome(action),
    }
}

pub fn dispatch_agent(action: AgentAction) -> Result<()> {
    cmd_agent(action)
}

// ───────────────────────────── implementations ─────────────────────────────

pub fn cmd_panel(action: &str, name: &str) -> Result<()> {
    match name {
        "settings" => match action {
            "toggle" => ipc_call("settings", "toggle", &[]),
            _ => ipc_call("settings", "open", &[]),
        },
        "agent" | "hexinagent" => match action {
            "toggle" => ipc_call("hexinagent", "toggle", &[]),
            _ => ipc_call("hexinagent", "open", &[]),
        },
        "power" => ipc_call("shell", action, &["control"]),
        other => ipc_call("panels", action, &[other]),
    }
}

pub fn cmd_close() -> Result<()> {
    ipc_call("panels", "close", &[])
}

pub fn cmd_lock() -> Result<()> {
    ipc_call("shell", "lock", &[])
}

pub fn cmd_notify(title: &str, body: Option<&str>) -> Result<()> {
    ipc_call("actions", "notify", &[title, body.unwrap_or("")])
}

pub fn cmd_audio(action: AudioAction) -> Result<()> {
    let method = match action {
        AudioAction::Up => "up",
        AudioAction::Down => "down",
        AudioAction::Mute => "mute",
        AudioAction::MicMute => "micMute",
    };
    ipc_call("audio", method, &[])
}

pub fn cmd_brightness(action: BrightnessAction) -> Result<()> {
    let method = match action {
        BrightnessAction::Up => "up",
        BrightnessAction::Down => "down",
    };
    ipc_call("brightness", method, &[])
}

pub fn cmd_media(action: MediaAction) -> Result<()> {
    let method = match action {
        MediaAction::PlayPause => "playPause",
        MediaAction::Next => "next",
        MediaAction::Previous => "previous",
    };
    ipc_call("media", method, &[])
}

pub fn cmd_notifications(action: NotificationAction) -> Result<()> {
    let method = match action {
        NotificationAction::Dnd => "toggleDnd",
        NotificationAction::Clear => "clear",
    };
    ipc_call("notifications", method, &[])
}

pub fn cmd_record(action: RecordAction) -> Result<()> {
    let method = match action {
        RecordAction::Region => "region",
        RecordAction::Fullscreen => "fullscreen",
        RecordAction::Stop => "stop",
        RecordAction::Toggle => "toggle",
    };
    ipc_call("recorder", method, &[])
}

pub fn cmd_welcome(action: WelcomeAction) -> Result<()> {
    let method = match action {
        WelcomeAction::Open => "open",
        WelcomeAction::Close => "close",
        WelcomeAction::Dismiss => "dismiss",
        WelcomeAction::Reset => "reset",
    };
    ipc_call("welcome", method, &[])
}

pub fn cmd_agent(action: AgentAction) -> Result<()> {
    match action {
        AgentAction::Toggle => ipc_call("hexinagent", "toggle", &[]),
        AgentAction::Open => ipc_call("hexinagent", "open", &[]),
        AgentAction::Hide => ipc_call("hexinagent", "hide", &[]),
        AgentAction::Settings => ipc_call("hexinagent", "settings", &[]),
        AgentAction::Chat => ipc_call("hexinagent", "chat", &[]),
        AgentAction::NewChat => ipc_call("hexinagent", "newChat", &[]),
        AgentAction::Ask { prompt } => {
            let text = prompt.join(" ");
            if text.trim().is_empty() {
                return Err("prompt cannot be empty".into());
            }
            ipc_call("hexinagent", "ask", &[&text])
        }
        AgentAction::Approve { call_id, approved } => ipc_call(
            "hexinagent",
            "approve",
            &[&call_id, if approved { "true" } else { "false" }],
        ),
        AgentAction::Stop => ipc_call("hexinagent", "stop", &[]),
        AgentAction::Test => ipc_call("hexinagent", "testConnection", &[]),
        AgentAction::Provider { name } => ipc_call("hexinagent", "setProvider", &[&name]),
        AgentAction::Model { name } => ipc_call("hexinagent", "setModel", &[&name]),
        AgentAction::BaseUrl { url } => ipc_call("hexinagent", "setBaseUrl", &[&url]),
        AgentAction::Key { provider, key } => ipc_call("hexinagent", "setKey", &[&provider, &key]),
        AgentAction::RemoveCustomModel { model } => {
            ipc_call("hexinagent", "removeCustomModel", &[&model])
        }
        AgentAction::Fastact { action } => fastact::dispatch(action),
    }
}
