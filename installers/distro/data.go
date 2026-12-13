package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"time"
)

// ── Graphics ───────────────────────────────────────────────────────────────

type gpu struct{ id, name, desc string }

var gpus = []gpu{
	{"auto", "Auto-detect", "Let the installer read the hardware"},
	{"intel", "Intel", "mesa + vulkan-intel + intel-ucode"},
	{"amd", "AMD", "mesa + vulkan-radeon + amd-ucode"},
	{"nvidia", "NVIDIA", "proprietary nvidia driver"},
	{"none", "None / VM", "no GPU driver (virtual machine)"},
}

func detectGPU() string {
	out, err := output(2*time.Second, "lspci")
	if err != nil {
		return "auto"
	}
	l := strings.ToLower(out)
	switch {
	case strings.Contains(l, "nvidia"):
		return "nvidia"
	case strings.Contains(l, "amd") || strings.Contains(l, "ati"):
		return "amd"
	case strings.Contains(l, "intel"):
		return "intel"
	}
	return "auto"
}

func gpuIndex(id string) int {
	for i, g := range gpus {
		if g.id == id {
			return i
		}
	}
	return 0
}

// ── Command helper ─────────────────────────────────────────────────────────

func output(timeout time.Duration, name string, args ...string) (string, error) {
	if _, err := exec.LookPath(name); err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	b, err := exec.CommandContext(ctx, name, args...).Output()
	return string(b), err
}

func nonEmptyLines(s string) []string {
	var out []string
	for _, l := range strings.Split(s, "\n") {
		if l = strings.TrimSpace(l); l != "" {
			out = append(out, l)
		}
	}
	return out
}

// ── Keyboard layouts ───────────────────────────────────────────────────────

var builtinKeymaps = strings.Fields(`
us uk de fr es it pt-latin1 br-abnt2 ru ua pl2 cz-qwerty sk-qwerty hu hr slovene
ro-std bg_bds-utf8 gr il tr_q-latin5 se-lat6 no dk-latin1 fi nl be-latin1
de_CH-latin1 fr_CH ca-multi cf latam es-cp850 is-latin1 lt lv et jp106 us-acentos
dvorak dvorak-programmer colemak colemak-dh us-intl uk-dvorak mac-us
`)

func loadKeymaps() []string {
	if runtime.GOOS == "linux" {
		if out, err := output(2*time.Second, "localectl", "list-keymaps", "--no-pager"); err == nil {
			if l := nonEmptyLines(out); len(l) >= 10 {
				return l
			}
		}
	}
	return append([]string(nil), builtinKeymaps...)
}

// detectKeymap reads the live environment's keymap so a fresh ISO does not
// silently install "us" for everyone.
func detectKeymap() string {
	if b, err := os.ReadFile("/etc/vconsole.conf"); err == nil {
		for _, l := range strings.Split(string(b), "\n") {
			if k, v, ok := strings.Cut(l, "="); ok && strings.TrimSpace(k) == "KEYMAP" {
				if v = strings.Trim(strings.TrimSpace(v), `"`); v != "" {
					return v
				}
			}
		}
	}
	if out, err := output(2*time.Second, "localectl", "status", "--no-pager"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if k, v, ok := strings.Cut(l, ":"); ok && strings.Contains(k, "VC Keymap") {
				if v = strings.TrimSpace(v); v != "" && v != "(unset)" {
					return v
				}
			}
		}
	}
	return "us"
}

// ── Timezones ──────────────────────────────────────────────────────────────

var builtinZones = strings.Fields(`
Africa/Cairo Africa/Johannesburg Africa/Lagos Africa/Nairobi America/Anchorage
America/Argentina/Buenos_Aires America/Bogota America/Chicago America/Denver
America/Halifax America/Los_Angeles America/Mexico_City America/New_York
America/Sao_Paulo America/Toronto America/Vancouver Asia/Baghdad Asia/Bangkok
Asia/Dhaka Asia/Dubai Asia/Hong_Kong Asia/Jakarta Asia/Karachi Asia/Kathmandu
Asia/Kolkata Asia/Kuala_Lumpur Asia/Manila Asia/Riyadh Asia/Seoul Asia/Shanghai
Asia/Singapore Asia/Tashkent Asia/Tehran Asia/Tokyo Atlantic/Reykjavik
Australia/Adelaide Australia/Brisbane Australia/Melbourne Australia/Perth
Australia/Sydney Europe/Amsterdam Europe/Athens Europe/Berlin Europe/Dublin
Europe/Istanbul Europe/Lisbon Europe/London Europe/Madrid Europe/Moscow
Europe/Paris Europe/Rome Europe/Stockholm Europe/Warsaw Europe/Zurich
Pacific/Auckland Pacific/Honolulu UTC
`)

var zoneRe = regexp.MustCompile(`^[A-Za-z]+(/[A-Za-z0-9_+\-]+)+$|^UTC$`)

func loadZones() []string {
	if runtime.GOOS == "linux" {
		if out, err := output(2*time.Second, "timedatectl", "list-timezones", "--no-pager"); err == nil {
			if l := nonEmptyLines(out); len(l) >= 50 {
				return l
			}
		}
		// zone1970.tab: code<TAB>coords<TAB>TZ<TAB>comment
		if b, err := os.ReadFile("/usr/share/zoneinfo/zone1970.tab"); err == nil {
			seen := map[string]bool{"UTC": true}
			zones := []string{"UTC"}
			for _, l := range strings.Split(string(b), "\n") {
				if strings.HasPrefix(l, "#") {
					continue
				}
				f := strings.Split(l, "\t")
				if len(f) >= 3 && zoneRe.MatchString(f[2]) && !seen[f[2]] {
					seen[f[2]] = true
					zones = append(zones, f[2])
				}
			}
			if len(zones) >= 50 {
				sort.Strings(zones)
				return zones
			}
		}
	}
	return append([]string(nil), builtinZones...)
}

// detectZone follows /etc/localtime, then asks timedatectl.
func detectZone() string {
	if p, err := filepath.EvalSymlinks("/etc/localtime"); err == nil {
		if _, rest, ok := strings.Cut(p, "/zoneinfo/"); ok && zoneRe.MatchString(rest) {
			return rest
		}
	}
	if out, err := output(2*time.Second, "timedatectl", "show", "-p", "Timezone", "--value"); err == nil {
		if z := strings.TrimSpace(out); zoneRe.MatchString(z) {
			return z
		}
	}
	return "UTC"
}

// ── Locales ────────────────────────────────────────────────────────────────

var builtinLocales = strings.Fields(`
en_US.UTF-8 en_GB.UTF-8 de_DE.UTF-8 fr_FR.UTF-8 es_ES.UTF-8 it_IT.UTF-8
pt_BR.UTF-8 pt_PT.UTF-8 nl_NL.UTF-8 pl_PL.UTF-8 ru_RU.UTF-8 uk_UA.UTF-8
tr_TR.UTF-8 sv_SE.UTF-8 nb_NO.UTF-8 da_DK.UTF-8 fi_FI.UTF-8 cs_CZ.UTF-8
el_GR.UTF-8 hu_HU.UTF-8 ro_RO.UTF-8 ja_JP.UTF-8 ko_KR.UTF-8 zh_CN.UTF-8
zh_TW.UTF-8 ar_SA.UTF-8 hi_IN.UTF-8 C.UTF-8
`)

func loadLocales() []string {
	seen := map[string]bool{}
	var out []string
	if b, err := os.ReadFile("/usr/share/i18n/SUPPORTED"); err == nil {
		for _, l := range strings.Split(string(b), "\n") {
			f := strings.Fields(l)
			if len(f) >= 1 && strings.HasSuffix(f[0], ".UTF-8") && !seen[f[0]] {
				seen[f[0]] = true
				out = append(out, f[0])
			}
		}
	}
	if len(out) < 5 {
		return append([]string(nil), builtinLocales...)
	}
	sort.Strings(out)
	return out
}

func detectLocale() string {
	if b, err := os.ReadFile("/etc/locale.conf"); err == nil {
		for _, l := range strings.Split(string(b), "\n") {
			if k, v, ok := strings.Cut(l, "="); ok && strings.TrimSpace(k) == "LANG" {
				if v = strings.Trim(strings.TrimSpace(v), `"`); v != "" {
					return v
				}
			}
		}
	}
	if v := strings.TrimSpace(os.Getenv("LANG")); v != "" {
		return v
	}
	return "en_US.UTF-8"
}

// ── Disks ──────────────────────────────────────────────────────────────────

type disk struct {
	dev, size, model, serial string
	bytes                    uint64
	removable, mounted, live bool
}

func (d disk) label() string {
	parts := []string{d.dev, d.size}
	if d.model != "" {
		parts = append(parts, d.model)
	}
	if d.serial != "" {
		parts = append(parts, "SN "+d.serial)
	}
	var flags []string
	if d.live {
		flags = append(flags, "LIVE MEDIA")
	}
	if d.removable {
		flags = append(flags, "removable")
	}
	if d.mounted {
		flags = append(flags, "mounted")
	}
	if len(flags) > 0 {
		parts = append(parts, "["+strings.Join(flags, ", ")+"]")
	}
	return strings.Join(parts, "  ")
}

var sampleDisks = []disk{
	{dev: "/dev/vda", size: "40G", model: "VirtIO Disk (sample)"},
	{dev: "/dev/nvme0n1", size: "512G", model: "Sample NVMe (sample)"},
	{dev: "/dev/sda", size: "1T", model: "Sample SATA SSD (sample)"},
}

var skipDisk = regexp.MustCompile(`^/dev/(loop|ram|zram|sr|fd|md|dm-)`)

type lsblkDevice struct {
	Name   string  `json:"name"`
	Size   uint64  `json:"size"`
	Model  *string `json:"model"`
	Serial *string `json:"serial"`
	RM     bool    `json:"rm"`
	Type   string  `json:"type"`
}

type lsblkReport struct {
	Blockdevices []lsblkDevice `json:"blockdevices"`
}

func deref(p *string) string {
	if p == nil {
		return ""
	}
	return strings.TrimSpace(*p)
}

func humanBytes(n uint64) string {
	if n == 0 {
		return "?"
	}
	units := []string{"B", "K", "M", "G", "T", "P"}
	f := float64(n)
	i := 0
	for f >= 1024 && i < len(units)-1 {
		f /= 1024
		i++
	}
	if i == 0 {
		return fmt.Sprintf("%d%s", n, units[i])
	}
	return fmt.Sprintf("%.0f%s", f, units[i])
}

// detectDisks lists whole disks via lsblk. The bool reports that the list is a
// sample (not a real probe), e.g. on macOS, in CI, or inside a container.
func detectDisks() ([]disk, bool) {
	if runtime.GOOS != "linux" {
		return append([]disk(nil), sampleDisks...), true
	}
	out, err := output(3*time.Second, "lsblk", "-Jbp", "-d", "-o", "NAME,SIZE,MODEL,SERIAL,RM,TYPE")
	if err != nil {
		return append([]disk(nil), sampleDisks...), true
	}
	var report lsblkReport
	if err := json.Unmarshal([]byte(out), &report); err != nil {
		return append([]disk(nil), sampleDisks...), true
	}
	live := liveDisk()
	var disks []disk
	for _, d := range report.Blockdevices {
		if d.Type != "disk" || skipDisk.MatchString(d.Name) {
			continue
		}
		disks = append(disks, disk{
			dev: d.Name, size: humanBytes(d.Size), bytes: d.Size,
			model: deref(d.Model), serial: deref(d.Serial),
			removable: d.RM, mounted: diskMounted(d.Name), live: d.Name == live,
		})
	}
	if len(disks) == 0 {
		return append([]disk(nil), sampleDisks...), true
	}
	sort.Slice(disks, func(i, j int) bool { return disks[i].dev < disks[j].dev })
	return disks, false
}

func diskMounted(dev string) bool {
	out, err := output(2*time.Second, "lsblk", "-rno", "MOUNTPOINT", dev)
	if err != nil {
		return false
	}
	return len(nonEmptyLines(out)) > 0
}

// liveDisk returns the whole disk that carries /run/archiso/bootmnt.
func liveDisk() string {
	if runtime.GOOS != "linux" {
		return ""
	}
	src, err := output(2*time.Second, "findmnt", "-n", "-o", "SOURCE", "/run/archiso/bootmnt")
	if err != nil {
		return ""
	}
	src = strings.TrimSpace(src)
	if src == "" {
		return ""
	}
	pk, err := output(2*time.Second, "lsblk", "-no", "PKNAME", src)
	if err == nil {
		if pk = strings.TrimSpace(pk); pk != "" {
			return "/dev/" + pk
		}
	}
	return src
}

// ── Preflight ──────────────────────────────────────────────────────────────

type check struct {
	name   string
	ok     bool
	detail string
}

// preflightChecks reports what the real installer needs. It never blocks the
// UI: a developer running --sim on a normal desktop will see honest failures.
func preflightChecks() []check {
	checks := []check{
		{name: "UEFI boot", ok: dirExists("/sys/firmware/efi"), detail: "/sys/firmware/efi"},
		{name: "Root access", ok: os.Geteuid() == 0, detail: "the backend must partition disks"},
		{name: "Arch environment", ok: fileExists("/etc/arch-release"), detail: "pacman + pacstrap"},
		{name: "Live medium", ok: dirExists("/run/archiso/bootmnt"), detail: "archiso boot mount"},
	}
	net, _ := output(2*time.Second, "ip", "-o", "route", "show", "default")
	checks = append(checks, check{name: "Network", ok: strings.TrimSpace(net) != "", detail: "default route"})

	var missing []string
	for _, tool := range []string{"sgdisk", "mkfs.btrfs", "cryptsetup", "pacstrap", "arch-chroot", "genfstab"} {
		if _, err := exec.LookPath(tool); err != nil {
			missing = append(missing, tool)
		}
	}
	detail := "install tools present"
	if len(missing) > 0 {
		detail = "missing: " + strings.Join(missing, ", ")
	}
	checks = append(checks, check{name: "Install tools", ok: len(missing) == 0, detail: detail})
	return checks
}

func dirExists(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.IsDir()
}

func fileExists(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

// ── Validation ─────────────────────────────────────────────────────────────

var (
	hostRe = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)
	userRe = regexp.MustCompile(`^[a-z_][a-z0-9_-]{0,31}$`)

	reservedUsers = map[string]bool{
		"root": true, "daemon": true, "bin": true, "sys": true, "nobody": true,
		"http": true, "git": true, "mail": true, "ftp": true, "systemd": true,
	}
)

// Each validator returns "" when the value is acceptable.

func validHost(s string) string {
	switch {
	case s == "":
		return "hostname cannot be empty"
	case len(s) > 63:
		return "hostname must be 63 characters or fewer"
	case !hostRe.MatchString(s):
		return "use lowercase letters, digits and hyphens; no leading or trailing hyphen"
	}
	return ""
}

func validUser(s string) string {
	switch {
	case s == "":
		return "username cannot be empty"
	case reservedUsers[s]:
		return "that name is reserved by the system"
	case !userRe.MatchString(s):
		return "start with a letter or _, then letters, digits, _ or - (max 32)"
	}
	return ""
}

func validPass(s string) string {
	switch {
	case len(s) < 8:
		return "at least 8 characters"
	case len(s) > 128:
		return "at most 128 characters"
	}
	return ""
}

// passScore returns 0..4 for the strength meter.
func passScore(s string) int {
	if s == "" {
		return 0
	}
	score := 0
	if len(s) >= 8 {
		score++
	}
	if len(s) >= 12 {
		score++
	}
	if len(s) >= 16 {
		score++
	}
	var lower, upper, digit, other bool
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z':
			lower = true
		case r >= 'A' && r <= 'Z':
			upper = true
		case r >= '0' && r <= '9':
			digit = true
		default:
			other = true
		}
	}
	classes := 0
	for _, b := range []bool{lower, upper, digit, other} {
		if b {
			classes++
		}
	}
	if classes >= 3 {
		score++
	}
	if len(s) < 8 && score > 1 {
		score = 1
	}
	return score
}
