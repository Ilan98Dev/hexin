package main

import (
	"bufio"
	"context"
	"errors"
	"io"
	"math/rand"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

// backendSource returns the installation script to run. An external
// HEXIN_BACKEND or ./hexin-shell-install.sh wins; otherwise the embedded copy
// is written to a private temporary file. Call the returned cleanup when done.
func backendSource() (path string, cleanup func(), err error) {
	if p := strings.TrimSpace(os.Getenv("HEXIN_BACKEND")); p != "" {
		return p, func() {}, nil
	}
	const external = "./hexin-shell-install.sh"
	if st, err := os.Stat(external); err == nil && st.Mode().IsRegular() {
		return external, func() {}, nil
	}

	f, err := os.CreateTemp("", "hexin-shell-install-*.sh")
	if err != nil {
		return "", func() {}, err
	}
	name := f.Name()
	cleanup = func() { _ = os.Remove(name) }
	if _, err := f.Write(embeddedBackend); err != nil {
		_ = f.Close()
		cleanup()
		return "", func() {}, err
	}
	if err := f.Chmod(0o700); err != nil {
		_ = f.Close()
		cleanup()
		return "", func() {}, err
	}
	if err := f.Close(); err != nil {
		cleanup()
		return "", func() {}, err
	}
	return name, cleanup, nil
}

// config is everything the wizard collects.
type config struct {
	User, Desktop, Configs       string // Configs: backup | merge | skip
	Update, Snapshot, Theme, AUR bool
}

func b2s(b bool) string {
	if b {
		return "1"
	}
	return "0"
}

// env is the contract with hexin-shell-install.sh.
func (c config) env() []string {
	return []string{
		"HEXIN_USER=" + c.User,
		"HEXIN_DESKTOP=" + c.Desktop,
		"HEXIN_CONFIGS=" + c.Configs,
		"HEXIN_UPDATE=" + b2s(c.Update),
		"HEXIN_SNAPSHOT=" + b2s(c.Snapshot),
		"HEXIN_THEME=" + b2s(c.Theme),
		"HEXIN_AUR=" + b2s(c.AUR),
	}
}

// installEvent is one update from the backend goroutine.
type installEvent struct {
	line    string
	step    string
	prog    float64
	setProg bool
	done    bool
	err     error
}

func waitEvent(ch <-chan installEvent) tea.Cmd {
	return func() tea.Msg {
		ev, ok := <-ch
		if !ok {
			return installEvent{done: true}
		}
		return ev
	}
}

// runInstall streams the backend (embedded or external) unless the caller
// asked for the built-in simulation. This program never modifies the system
// itself.
func runInstall(ctx context.Context, cfg config, forceSim bool, ch chan<- installEvent) {
	defer close(ch)
	if !forceSim {
		runScript(ctx, cfg, ch)
		return
	}
	runSimulation(ctx, cfg, ch)
}

var ansiRe = regexp.MustCompile(`\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07`)

func cleanLine(s string) string {
	if i := strings.LastIndex(s, "\r"); i >= 0 {
		s = s[i+1:]
	}
	s = ansiRe.ReplaceAllString(s, "")
	s = strings.Map(func(r rune) rune {
		switch {
		case r == '\t':
			return ' '
		case r < 0x20 || r == 0x7f:
			return -1
		}
		return r
	}, s)
	return strings.TrimRight(s, " ")
}

// parseLine understands "::step <label>" and "::progress <0-100>".
func parseLine(raw string) installEvent {
	l := cleanLine(raw)
	switch {
	case strings.HasPrefix(l, "::progress "):
		if v, err := strconv.ParseFloat(strings.TrimSpace(l[len("::progress "):]), 64); err == nil {
			return installEvent{prog: v / 100, setProg: true}
		}
	case strings.HasPrefix(l, "::step "):
		s := strings.TrimSpace(l[len("::step "):])
		return installEvent{step: s, line: "▸ " + s}
	}
	return installEvent{line: l}
}

func runScript(ctx context.Context, cfg config, ch chan<- installEvent) {
	path, cleanup, err := backendSource()
	if err != nil {
		ch <- installEvent{done: true, err: err}
		return
	}
	defer cleanup()

	var cmd *exec.Cmd
	if st, err := os.Stat(path); err == nil && st.Mode()&0o111 != 0 {
		cmd = exec.CommandContext(ctx, path)
	} else {
		cmd = exec.CommandContext(ctx, "bash", path)
	}
	cmd.Env = append(os.Environ(), cfg.env()...)

	pr, pw := io.Pipe()
	cmd.Stdout, cmd.Stderr = pw, pw
	if err := cmd.Start(); err != nil {
		ch <- installEvent{done: true, err: err}
		return
	}
	scanned := make(chan struct{})
	go func() {
		defer close(scanned)
		sc := bufio.NewScanner(pr)
		sc.Buffer(make([]byte, 64*1024), 1<<20)
		for sc.Scan() {
			ev := parseLine(sc.Text())
			if ev.line == "" && !ev.setProg && ev.step == "" {
				continue
			}
			ch <- ev
		}
		_, _ = io.Copy(io.Discard, pr)
	}()
	err = cmd.Wait()
	_ = pw.Close()
	<-scanned
	if ctx.Err() != nil {
		err = errors.New("installation cancelled — the system may be partly installed; check the backup and snapshot")
	}
	ch <- installEvent{done: true, err: err}
}

// ── Simulation ─────────────────────────────────────────────────────────────

type simLine struct{ step, text string }

func pkgsFor(desktop string) []string {
	minimal := []string{
		"base-devel", "git", "networkmanager",
		"pipewire", "pipewire-alsa", "pipewire-pulse", "wireplumber",
		"xdg-desktop-portal", "xdg-desktop-portal-hyprland", "xdg-desktop-portal-gtk",
		"xdg-utils", "polkit", "gnome-keyring", "libnotify", "upower",
		"wl-clipboard", "cliphist", "brightnessctl", "grim", "slurp",
		"ttf-jetbrains-mono-nerd", "ttf-fantasque-nerd", "noto-fonts", "noto-fonts-emoji",
		"bluez", "bluez-utils", "pacman-contrib",
		"hyprland", "quickshell", "hexin",
		"hypridle", "hyprpolkitagent", "hyprsunset", "hyprpicker",
		"matugen", "python", "lua", "ydotool", "kitty", "qt6ct", "cava",
	}
	switch desktop {
	case "full":
		return append(minimal, "nautilus", "pavucontrol", "spotify-launcher", "gpu-screen-recorder")
	case "minimal":
		return minimal
	}
	return []string{"base-devel", "git", "hexin"}
}

func simPlan(c config) []simLine {
	var p []simLine
	add := func(step string, lines ...string) {
		for _, l := range lines {
			p = append(p, simLine{step, l})
		}
	}
	add("Preflight", "[sim] SIMULATION — your system will not be changed",
		"user="+c.User+"  profile="+c.Desktop+"  configs="+c.Configs,
		"Checking pacman database lock ... ok", "Checking free space on / ... ok")
	if c.Snapshot {
		add("Safety snapshot", "$ btrfs subvolume snapshot -r / /.snapshots/pre-hexin-20260101-120000",
			"Snapshot created: /.snapshots/pre-hexin-20260101-120000")
	}
	add("Hexin repository",
		"$ backup /etc/pacman.conf -> /etc/pacman.conf.hexin-backup",
		"$ add [hexin] to /etc/pacman.conf",
		"  Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/$arch",
		"$ pacman -Sy --noconfirm",
		"Hexin package database synced")
	if c.Update {
		add("Updating system", "$ pacman -Syu --noconfirm", ":: Synchronizing package databases...",
			":: Starting full system upgrade...", "upgrading 38 packages ... done")
	}
	if c.AUR {
		add("AUR helper", "$ git clone https://aur.archlinux.org/paru-bin.git", "$ makepkg -si --noconfirm", "paru installed")
	}
	pk := pkgsFor(c.Desktop)
	if c.Theme && c.Desktop != "bare" {
		pk = append(pk, "sddm", "plymouth")
	}
	add("Installing packages", "$ pacman -S --needed --noconfirm "+strings.Join(pk, " "))
	for _, n := range pk {
		add("Installing packages", "installing "+n+" ... done")
	}
	switch c.Configs {
	case "backup":
		add("Applying configs", "$ mkdir -p /home/"+c.User+"/.hexin-backup/2026-01-01",
			"backed up ~/.config/hypr", "backed up ~/.config/kitty", "backed up ~/.bashrc",
			"installed Hexin configs for "+c.User)
	case "merge":
		add("Applying configs", "kept existing ~/.config/hypr", "added 14 missing Hexin config files")
	default:
		add("Applying configs", "skipped — dotfiles left untouched")
	}
	if c.Theme {
		add("Theming", "$ plymouth-set-default-theme hexin   # only when the theme is installed",
			"kept the current Plymouth splash when no hexin theme is present")
	}
	add("Finishing up", "$ systemctl enable --now NetworkManager",
		"$ systemctl enable --now bluetooth",
		"Installation complete — nothing was changed")
	if c.Configs != "skip" {
		add("Finishing up", "ok: ~/.config/quickshell/hexin/shell.qml",
			"ok: ~/.config/hypr/hyprland.lua", "ok: ~/.config/hexin/settings.json")
	}
	add("Finishing up", "$ hexin doctor", "Log out and choose Hyprland at the login screen")
	return p
}

func runSimulation(ctx context.Context, cfg config, ch chan<- installEvent) {
	plan := simPlan(cfg)
	failAt := -1
	if os.Getenv("HEXIN_SIM_FAIL") == "1" {
		failAt = len(plan) * 7 / 10
	}
	rng := rand.New(rand.NewSource(time.Now().UnixNano()))
	last := ""
	for i, ln := range plan {
		if ctx.Err() != nil {
			ch <- installEvent{done: true, err: errors.New("installation cancelled")}
			return
		}
		if i == failAt {
			ch <- installEvent{line: "error: failed retrieving file (simulated failure)"}
			ch <- installEvent{done: true, err: errors.New("simulated failure while installing packages (HEXIN_SIM_FAIL=1)")}
			return
		}
		ev := installEvent{line: ln.text, prog: float64(i) / float64(len(plan)), setProg: true}
		if ln.step != last {
			ev.step, last = ln.step, ln.step
		}
		ch <- ev
		select {
		case <-ctx.Done():
		case <-time.After(time.Duration(35+rng.Intn(110)) * time.Millisecond):
		}
	}
	ch <- installEvent{prog: 1, setProg: true}
	ch <- installEvent{done: true}
}
