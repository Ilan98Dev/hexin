package main

import (
	"os"
	"strings"
	"testing"
)

func TestParseLineControl(t *testing.T) {
	cases := []struct {
		name    string
		raw     string
		secret  string
		line    string
		step    string
		errMsg  string
		prog    float64
		setProg bool
	}{
		{"step", "::step Formatting", "", "▸ Formatting", "Formatting", "", 0, false},
		{"progress", "::progress 42", "", "", "", "", 0.42, true},
		{"warn", "::warn disk is slow", "", "⚠ disk is slow", "", "", 0, false},
		{"error", "::error pacstrap failed", "", "✗ pacstrap failed", "", "pacstrap failed", 0, false},
		{"plain", "hello", "", "hello", "", "", 0, false},
		{"masked", "password hunter2", "hunter2", "password ••••", "", "", 0, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ev := parseLine(tc.raw, tc.secret)
			if ev.line != tc.line || ev.step != tc.step || ev.errMsg != tc.errMsg ||
				ev.prog != tc.prog || ev.setProg != tc.setProg {
				t.Fatalf("got %+v, want line=%q step=%q err=%q prog=%v set=%v",
					ev, tc.line, tc.step, tc.errMsg, tc.prog, tc.setProg)
			}
		})
	}
}

func TestSecretsUsePrivateFiles(t *testing.T) {
	cfg := config{Pass: "user-pass-123", LuksPass: "luks-pass-456", LUKS: true}
	dir, env, cleanup, err := cfg.secrets()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(cleanup)

	info, err := os.Stat(dir)
	if err != nil {
		t.Fatal(err)
	}
	if perm := info.Mode().Perm(); perm != 0o700 {
		t.Fatalf("secrets directory mode = %o, want 700", perm)
	}

	find := func(key string) string {
		for _, e := range env {
			if strings.HasPrefix(e, key+"=") {
				return strings.TrimPrefix(e, key+"=")
			}
		}
		return ""
	}

	for key, want := range map[string]string{
		"HEXIN_USER_PASS_FILE": cfg.Pass,
		"HEXIN_LUKS_PASS_FILE": cfg.LuksPass,
	} {
		path := find(key)
		if path == "" {
			t.Fatalf("%s is missing from the environment", key)
		}
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if perm := info.Mode().Perm(); perm != 0o600 {
			t.Fatalf("%s mode = %o, want 600", key, perm)
		}
		body, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if string(body) != want {
			t.Fatalf("%s content = %q, want %q", key, body, want)
		}
	}

	cleanup()
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatalf("secrets directory still exists after cleanup")
	}
}

func TestEnvNeverCarriesThePassword(t *testing.T) {
	cfg := config{Pass: "hunter2-secret", LUKS: true, LuksPass: "luks-secret"}
	env := cfg.env("/run/hexin-secrets")
	for _, e := range env {
		if strings.Contains(e, "hunter2-secret") || strings.Contains(e, "luks-secret") {
			t.Fatalf("environment leaks a password: %s", e)
		}
		if strings.HasPrefix(e, "HEXIN_PASS=") {
			t.Fatalf("environment still uses HEXIN_PASS: %s", e)
		}
	}
}

func TestSimulationPlanMatchesTheBackend(t *testing.T) {
	plan := simPlan(config{
		Keymap: "us", TZ: "UTC", Locale: "en_US.UTF-8",
		Disk: "/dev/vda", DiskSerial: "SN1", DiskBytes: 1 << 30,
		Host: "hexin", User: "hexin", GPU: "auto", SwapGiB: 4,
		LUKS: true, Snapshots: true,
	})
	var b strings.Builder
	for _, line := range plan {
		b.WriteString(line.text)
		b.WriteString("\n")
	}
	body := b.String()
	for _, want := range []string{
		"cryptsetup luksFormat", "arch-chroot", "genfstab", "bootctl",
		"chown -R hexin:hexin", "systemctl enable greetd",
	} {
		if !strings.Contains(body, want) {
			t.Errorf("simulation plan is missing %q", want)
		}
	}
	if strings.Contains(body, "hexinagent") {
		t.Error("simulation plan still installs a non-existent hexinagent package")
	}
}

func TestNextSkipsTheLuksStepWhenEncryptionIsOff(t *testing.T) {
	m := &model{step: stLayout, forceSim: true}
	m.next()
	if m.step != stGpu {
		t.Fatalf("without LUKS, next from layout = %v, want graphics", m.step)
	}

	m = &model{step: stLayout, forceSim: true, luks: true}
	m.next()
	if m.step != stLuksPass {
		t.Fatalf("with LUKS, next from layout = %v, want encryption", m.step)
	}
	m.next()
	if m.step != stGpu {
		t.Fatalf("after encryption, next = %v, want graphics", m.step)
	}
}

func TestDiskLabelShowsIdentityAndFlags(t *testing.T) {
	d := disk{dev: "/dev/sda", size: "1T", model: "Example", serial: "SN1", live: true, mounted: true}
	label := d.label()
	for _, want := range []string{"/dev/sda", "1T", "Example", "SN1", "LIVE MEDIA", "mounted"} {
		if !strings.Contains(label, want) {
			t.Errorf("label %q is missing %q", label, want)
		}
	}
}
