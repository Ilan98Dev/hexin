package main

import (
	"bufio"
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// ── Desktop profiles ───────────────────────────────────────────────────────

type desktop struct{ id, name, desc string }

var desktops = []desktop{
	{"full", "Full", "Hyprland + Quickshell + HexinAgent"},
	{"minimal", "Minimal", "Hyprland + Quickshell"},
	{"bare", "Core only", "Hexin base tweaks, no desktop changes"},
}

// ── Existing-config strategies ─────────────────────────────────────────────

type cfgMode struct{ id, name, desc string }

var cfgModes = []cfgMode{
	{"backup", "Back up & replace", "Move what Hexin touches to ~/.hexin-backup, then install Hexin configs"},
	{"merge", "Merge", "Keep your files; only add Hexin configs that don't exist yet"},
	{"skip", "Packages only", "Install software but leave every dotfile alone"},
}

// ── System probe ───────────────────────────────────────────────────────────

type sysinfo struct {
	Sample     bool // true when not a real Arch probe (dev machine / non-Linux)
	Distro     string
	IsArch     bool
	Btrfs      bool
	FS         string
	FreeGiB    int
	Bootloader string
	Hyprland   bool
	Users      []string
}

func output(timeout time.Duration, name string, args ...string) (string, error) {
	if _, err := exec.LookPath(name); err != nil {
		return "", err
	}
	ctx, cancel := context.WithCancel(context.Background())
	t := time.AfterFunc(timeout, cancel)
	defer t.Stop()
	defer cancel()
	b, err := exec.CommandContext(ctx, name, args...).Output()
	return string(b), err
}

func osRelease() map[string]string {
	kv := map[string]string{}
	f, err := os.Open("/etc/os-release")
	if err != nil {
		return kv
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if k, v, ok := strings.Cut(sc.Text(), "="); ok {
			kv[k] = strings.Trim(v, `"'`)
		}
	}
	return kv
}

func realUsers() []string {
	f, err := os.Open("/etc/passwd")
	if err != nil {
		return nil
	}
	defer f.Close()
	var users []string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		p := strings.Split(sc.Text(), ":")
		if len(p) < 7 {
			continue
		}
		uid, err := strconv.Atoi(p[2])
		if err != nil || uid < 1000 || uid >= 60000 {
			continue
		}
		if sh := p[6]; strings.HasSuffix(sh, "nologin") || strings.HasSuffix(sh, "false") {
			continue
		}
		users = append(users, p[0])
	}
	return users
}

func detectBootloader() string {
	switch {
	case exists("/boot/loader/loader.conf") || exists("/efi/loader/loader.conf"):
		return "systemd-boot"
	case exists("/etc/default/grub") || exists("/boot/grub/grub.cfg"):
		return "GRUB"
	case exists("/boot/refind_linux.conf"):
		return "rEFInd"
	}
	return "unknown"
}

func exists(p string) bool { _, err := os.Stat(p); return err == nil }

func freeGiB(path string) int {
	out, err := output(2*time.Second, "df", "-Pk", path)
	if err != nil {
		return -1
	}
	l := strings.Split(strings.TrimSpace(out), "\n")
	if len(l) < 2 {
		return -1
	}
	f := strings.Fields(l[len(l)-1])
	if len(f) < 4 {
		return -1
	}
	kb, err := strconv.ParseInt(f[3], 10, 64)
	if err != nil {
		return -1
	}
	return int(kb / 1024 / 1024)
}

func sampleSystem() sysinfo {
	return sysinfo{Sample: true, Distro: "Arch Linux (sample)", IsArch: true, Btrfs: true, FS: "btrfs",
		FreeGiB: 86, Bootloader: "systemd-boot", Users: []string{"ilhan", "guest"}}
}

func probeSystem() sysinfo {
	if runtime.GOOS != "linux" {
		return sampleSystem()
	}
	rel := osRelease()
	s := sysinfo{Distro: rel["PRETTY_NAME"], FS: "unknown", Bootloader: detectBootloader(), Users: realUsers()}
	s.IsArch = rel["ID"] == "arch" || strings.Contains(" "+rel["ID_LIKE"]+" ", " arch ")
	if out, err := output(2*time.Second, "findmnt", "-no", "FSTYPE", "/"); err == nil {
		if fs := strings.TrimSpace(out); fs != "" {
			s.FS, s.Btrfs = fs, fs == "btrfs"
		}
	}
	s.FreeGiB = freeGiB("/")
	_, err := output(2*time.Second, "pacman", "-Q", "hyprland")
	s.Hyprland = err == nil
	if s.Distro == "" {
		s.Distro = "unknown Linux"
	}
	return s
}

// ── Preflight checks ───────────────────────────────────────────────────────

type status int

const (
	ckPending status = iota
	ckPass
	ckWarn
	ckFail
)

type check struct {
	name   string
	st     status
	detail string
	done   bool
}

var checkNames = []string{"Arch Linux", "pacman", "Network", "Free space", "Filesystem", "Bootloader"}

const minFreeGiB = 10

// runCheck evaluates one check. It only reads system state.
func runCheck(i int, s sysinfo) check {
	c := check{name: checkNames[i], done: true}
	sample := ""
	if s.Sample {
		sample = " (sample)"
	}
	switch i {
	case 0:
		if s.IsArch {
			c.st, c.detail = ckPass, s.Distro
		} else {
			c.st, c.detail = ckFail, s.Distro+" — Hexin installation needs Arch or an Arch derivative"
		}
	case 1:
		if s.Sample {
			c.st, c.detail = ckPass, "found"+sample
		} else if _, err := exec.LookPath("pacman"); err != nil {
			c.st, c.detail = ckFail, "pacman not found"
		} else {
			c.st, c.detail = ckPass, "found"
		}
	case 2:
		if s.Sample {
			c.st, c.detail = ckPass, "reachable"+sample
			break
		}
		conn, err := net.DialTimeout("tcp", "archlinux.org:443", 2*time.Second)
		if err != nil {
			c.st, c.detail = ckFail, "cannot reach archlinux.org — packages need a connection"
		} else {
			_ = conn.Close()
			c.st, c.detail = ckPass, "archlinux.org reachable"
		}
	case 3:
		switch {
		case s.FreeGiB < 0:
			c.st, c.detail = ckWarn, "could not measure free space"
		case s.FreeGiB < minFreeGiB:
			c.st, c.detail = ckFail, fmt.Sprintf("%d GiB free on / — need at least %d GiB", s.FreeGiB, minFreeGiB)
		case s.FreeGiB < 20:
			c.st, c.detail = ckWarn, fmt.Sprintf("%d GiB free on / — tight for the full profile", s.FreeGiB)
		default:
			c.st, c.detail = ckPass, fmt.Sprintf("%d GiB free on /%s", s.FreeGiB, sample)
		}
	case 4:
		if s.Btrfs {
			c.st, c.detail = ckPass, "Btrfs — a safety snapshot is available"
		} else {
			c.st, c.detail = ckWarn, s.FS+" — no snapshot, configs are still backed up"
		}
	case 5:
		if s.Bootloader == "unknown" {
			c.st, c.detail = ckWarn, "not detected — boot entries will be left alone"
		} else {
			c.st, c.detail = ckPass, s.Bootloader+sample
		}
	}
	return c
}
