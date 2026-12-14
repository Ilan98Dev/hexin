package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

// backendSource returns the disk installer to run. HEXIN_BACKEND or a local
// ./hexin-install.sh wins; otherwise the embedded copy is written to a private
// temporary file. Call the returned cleanup when done.
func backendSource() (path string, cleanup func(), err error) {
	if p := strings.TrimSpace(os.Getenv("HEXIN_BACKEND")); p != "" {
		return p, func() {}, nil
	}
	const external = "./hexin-install.sh"
	if st, err := os.Stat(external); err == nil && st.Mode().IsRegular() {
		return external, func() {}, nil
	}

	f, err := os.CreateTemp("", "hexin-install-*.sh")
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
	Keymap, TZ, Locale, Disk, DiskSerial string
	DiskBytes                            uint64
	Host, User, Pass, LuksPass, GPU      string
	SwapGiB                              int
	LUKS, Snapshots, AUR                 bool
}

func b2s(b bool) string {
	if b {
		return "1"
	}
	return "0"
}

// env is the non-secret part of the contract with ./hexin-install.sh. Secrets
// travel through 0600 files so they never appear in the process environment.
func (c config) env(secretDir string) []string {
	env := []string{
		"HEXIN_KEYMAP=" + c.Keymap,
		"HEXIN_TZ=" + c.TZ,
		"HEXIN_LOCALE=" + c.Locale,
		"HEXIN_DISK=" + c.Disk,
		"HEXIN_DISK_SERIAL=" + c.DiskSerial,
		"HEXIN_DISK_BYTES=" + strconv.FormatUint(c.DiskBytes, 10),
		"HEXIN_HOST=" + c.Host,
		"HEXIN_USER=" + c.User,
		"HEXIN_SWAP_GIB=" + strconv.Itoa(c.SwapGiB),
		"HEXIN_LUKS=" + b2s(c.LUKS),
		"HEXIN_SNAPSHOTS=" + b2s(c.Snapshots),
		"HEXIN_GPU=" + c.GPU,
		"HEXIN_AUR=" + b2s(c.AUR),
		// The wizard has already required the user to type ERASE. The backend
		// still refuses without this, so direct invocation cannot wipe a disk.
		"HEXIN_CONFIRM_ERASE=ERASE",
		"HEXIN_SECRETS_DIR=" + secretDir,
	}
	return env
}

// secrets writes the passwords to a private directory and returns the paths.
// The caller must call cleanup once the backend has exited.
func (c config) secrets() (dir string, env []string, cleanup func(), err error) {
	dir, err = os.MkdirTemp("", "hexin-secrets-")
	if err != nil {
		return "", nil, nil, fmt.Errorf("could not create a secrets directory: %w", err)
	}
	cleanup = func() { _ = os.RemoveAll(dir) }
	if err = os.Chmod(dir, 0o700); err != nil {
		cleanup()
		return "", nil, nil, err
	}

	write := func(name, value string) (string, error) {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(value), 0o600); err != nil {
			return "", fmt.Errorf("could not write %s: %w", name, err)
		}
		return path, nil
	}

	userFile, err := write("user.pass", c.Pass)
	if err != nil {
		cleanup()
		return "", nil, nil, err
	}
	env = append(env, "HEXIN_USER_PASS_FILE="+userFile)

	if c.LUKS {
		luksFile, err := write("luks.pass", c.LuksPass)
		if err != nil {
			cleanup()
			return "", nil, nil, err
		}
		env = append(env, "HEXIN_LUKS_PASS_FILE="+luksFile)
	}
	return dir, env, cleanup, nil
}

// installEvent is one update from the backend goroutine.
type installEvent struct {
	line    string  // log line ("" = none)
	step    string  // new step label ("" = unchanged)
	prog    float64 // 0..1, valid when setProg
	setProg bool
	errMsg  string // a ::error message from the backend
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

// dryRun reports that the backend will validate and print its plan without
// writing. The UI still runs the real script, so label the result honestly.
func dryRun() bool { return os.Getenv("HEXIN_DRY_RUN") == "1" }

// runInstall streams the backend (embedded or external) unless the caller asks
// for the built-in simulation. It never runs destructive commands itself. It
// always ends with a done event.
func runInstall(ctx context.Context, cfg config, forceSim bool, ch chan<- installEvent) {
	defer close(ch)
	if !forceSim {
		runScript(ctx, cfg, ch)
		return
	}
	runSimulation(ctx, cfg, ch)
}

var ansiRe = regexp.MustCompile(`\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07`)

// cleanLine strips escapes/control characters and keeps text after a CR, so
// child progress output can't break the layout.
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

// parseLine understands the backend's control lines:
//
//	::step <label>      sets the current step label
//	::progress <0-100>  sets the progress bar
//	::warn <message>    a non-fatal warning
//	::error <message>   the reason the installation failed
func parseLine(raw string, secrets ...string) installEvent {
	l := cleanLine(raw)
	for _, secret := range secrets {
		if secret != "" {
			l = strings.ReplaceAll(l, secret, "••••")
		}
	}
	switch {
	case strings.HasPrefix(l, "::progress "):
		if v, err := strconv.ParseFloat(strings.TrimSpace(l[len("::progress "):]), 64); err == nil {
			return installEvent{prog: v / 100, setProg: true}
		}
	case strings.HasPrefix(l, "::step "):
		s := strings.TrimSpace(l[len("::step "):])
		return installEvent{step: s, line: "▸ " + s}
	case strings.HasPrefix(l, "::warn "):
		s := strings.TrimSpace(l[len("::warn "):])
		return installEvent{line: "⚠ " + s}
	case strings.HasPrefix(l, "::error "):
		s := strings.TrimSpace(l[len("::error "):])
		return installEvent{line: "✗ " + s, errMsg: s}
	}
	return installEvent{line: l}
}

func runScript(ctx context.Context, cfg config, ch chan<- installEvent) {
	secretDir, secretEnv, cleanup, err := cfg.secrets()
	if err != nil {
		ch <- installEvent{done: true, err: err}
		return
	}
	defer cleanup()

	path, scriptCleanup, err := backendSource()
	if err != nil {
		ch <- installEvent{done: true, err: err}
		return
	}
	defer scriptCleanup()

	var cmd *exec.Cmd
	if st, err := os.Stat(path); err == nil && st.Mode()&0o111 != 0 {
		cmd = exec.CommandContext(ctx, path)
	} else {
		cmd = exec.CommandContext(ctx, "bash", path)
	}
	cmd.Env = append(os.Environ(), append(cfg.env(secretDir), secretEnv...)...)

	pr, pw := io.Pipe()
	cmd.Stdout, cmd.Stderr = pw, pw
	if err := cmd.Start(); err != nil {
		ch <- installEvent{done: true, err: err}
		return
	}

	var scriptErr error
	scanned := make(chan struct{})
	go func() {
		defer close(scanned)
		sc := bufio.NewScanner(pr)
		sc.Buffer(make([]byte, 64*1024), 1<<20)
		for sc.Scan() {
			ev := parseLine(sc.Text(), cfg.Pass, cfg.LuksPass)
			if ev.errMsg != "" {
				scriptErr = errors.New(ev.errMsg)
			}
			if ev.line == "" && !ev.setProg && ev.step == "" {
				continue
			}
			ch <- ev
		}
		_, _ = io.Copy(io.Discard, pr) // never block the child on an oversized line
	}()

	err = cmd.Wait()
	_ = pw.Close()
	<-scanned
	if ctx.Err() != nil {
		err = errors.New("installation cancelled")
	} else if err != nil && scriptErr != nil {
		err = scriptErr
	}
	ch <- installEvent{done: true, err: err}
}

// ── Simulation ─────────────────────────────────────────────────────────────

type simLine struct{ step, text string }

func simPlan(c config) []simLine {
	var p []simLine
	add := func(step string, lines ...string) {
		for _, l := range lines {
			p = append(p, simLine{step, l})
		}
	}
	root := "/mnt"
	esp := "/dev/disk/by-partlabel/ESP"
	part := "/dev/disk/by-partlabel/hexin"
	rootDev := part
	if c.LUKS {
		rootDev = "/dev/mapper/cryptroot"
	}

	add("Preflight",
		"[sim] SIMULATION — no disk will be touched",
		"keymap="+c.Keymap+"  locale="+c.Locale+"  timezone="+c.TZ,
		"Checking UEFI boot mode ... ok",
		"Checking network connectivity ... ok",
		"Verifying "+c.Disk+" (serial "+c.DiskSerial+", "+humanBytes(c.DiskBytes)+") ... ok",
		"Checking the disk is not mounted and is not the live medium ... ok",
		"Synchronising system clock ... ok")
	add("Partitioning "+c.Disk,
		"$ sgdisk --zap-all "+c.Disk,
		"$ sgdisk -n1:0:+1G -t1:ef00 -c1:ESP "+c.Disk,
		"$ sgdisk -n2:0:0 -t2:8300 -c2:hexin "+c.Disk,
		"$ partprobe "+c.Disk)
	if c.LUKS {
		add("Encrypting",
			"$ cryptsetup luksFormat --type luks2 --batch-mode --key-file - "+part,
			"$ cryptsetup open --key-file - "+part+" cryptroot",
			"Key slot 0 created")
	}
	add("Creating Btrfs layout",
		"$ mkfs.fat -F32 -n ESP "+esp,
		"$ mkfs.btrfs -f -L hexin "+rootDev,
		"$ btrfs subvolume create "+root+"/@",
		"$ btrfs subvolume create "+root+"/@home",
		"$ btrfs subvolume create "+root+"/@log",
		"$ btrfs subvolume create "+root+"/@pkg")
	if c.Snapshots {
		add("Creating Btrfs layout", "$ btrfs subvolume create "+root+"/@snapshots")
	}
	add("Mounting",
		"$ mount -o compress=zstd:3,noatime,subvol=@ "+rootDev+" "+root,
		"$ mount -o subvol=@home ... "+root+"/home",
		"$ mount -o subvol=@log ... "+root+"/var/log",
		"$ mount -o subvol=@pkg ... "+root+"/var/cache/pacman/pkg",
		"$ mount "+esp+" "+root+"/boot")
	if c.SwapGiB > 0 {
		add("Mounting", fmt.Sprintf("$ btrfs filesystem mkswapfile --size %dg %s/swap/swapfile", c.SwapGiB, root))
	}

	pkgs := "base linux linux-firmware btrfs-progs sudo networkmanager" +
		" hyprland quickshell pipewire wireplumber sddm plymouth ..."
	add("Installing base system", "$ pacstrap -K "+root+" "+pkgs)
	for _, name := range strings.Fields(pkgs) {
		add("Installing base system", "installing "+name+" ... done")
	}
	add("Writing fstab", "$ genfstab -U "+root+" > "+root+"/etc/fstab")

	add("Configuring system",
		"$ arch-chroot "+root+" ln -sf /usr/share/zoneinfo/"+c.TZ+" /etc/localtime",
		"$ echo LANG="+c.Locale+" > /etc/locale.conf && locale-gen",
		"$ echo KEYMAP="+c.Keymap+" > /etc/vconsole.conf",
		"$ echo "+c.Host+" > /etc/hostname",
		"$ useradd -m -G wheel,input -s /bin/bash "+c.User,
		"$ chpasswd  (password supplied on stdin, hidden)",
		"$ mkinitcpio -P")
	if c.LUKS {
		add("Configuring system", "$ encrypt hook enabled in /etc/mkinitcpio.conf")
	}
	add("Installing bootloader",
		"$ bootctl install",
		"$ write /boot/loader/entries/hexin.conf (root=UUID=..., options)")
	add("Installing desktop",
		"$ copying the Hexin config tree into /home/"+c.User+"/.config",
		"$ installing helper scripts into /home/"+c.User+"/.local/bin",
		"$ chown -R "+c.User+":"+c.User+" /home/"+c.User)
	if c.AUR {
		add("Installing desktop", "$ AUR packages requested (needs prebuilt packages or a helper)")
	}
	add("Enabling services",
		"$ systemctl enable NetworkManager",
		"$ systemctl enable bluetooth",
		"$ systemctl enable fstrim.timer")
	add("Enabling services", "$ systemctl enable sddm")
	add("Finishing up", "$ umount -R "+root, "Simulation complete — nothing was written")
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
			ch <- installEvent{line: "✗ failed retrieving file (simulated failure)", errMsg: "simulated failure while installing packages (HEXIN_SIM_FAIL=1)"}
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
