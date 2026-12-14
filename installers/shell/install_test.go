package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEmbeddedBackendMatchesTheScript(t *testing.T) {
	want, err := os.ReadFile("hexin-shell-install.sh")
	if err != nil {
		t.Fatal(err)
	}
	if string(embeddedBackend) != string(want) {
		t.Fatal("embeddedBackend differs from hexin-shell-install.sh; rebuild the binary")
	}
}

func TestBackendSourcePrefersAnExternalScript(t *testing.T) {
	path := filepath.Join(t.TempDir(), "backend.sh")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HEXIN_BACKEND", path)

	got, cleanup, err := backendSource()
	if err != nil {
		t.Fatal(err)
	}
	defer cleanup()
	if got != path {
		t.Fatalf("backendSource = %q, want %q", got, path)
	}
}

func TestBackendSourceWritesTheEmbeddedScript(t *testing.T) {
	t.Setenv("HEXIN_BACKEND", "")
	t.Chdir(t.TempDir())
	got, cleanup, err := backendSource()
	if err != nil {
		t.Fatal(err)
	}

	info, err := os.Stat(got)
	if err != nil {
		t.Fatal(err)
	}
	if perm := info.Mode().Perm(); perm != 0o700 {
		t.Fatalf("embedded backend mode = %o, want 700", perm)
	}
	body, err := os.ReadFile(got)
	if err != nil {
		t.Fatal(err)
	}
	if string(body) != string(embeddedBackend) {
		t.Fatal("temporary backend does not contain the embedded script")
	}

	cleanup()
	if _, err := os.Stat(got); !os.IsNotExist(err) {
		t.Fatalf("temporary backend still exists after cleanup")
	}
}

func TestEnvUsesTheBackendContract(t *testing.T) {
	cfg := config{User: "hexin", Desktop: "full", Configs: "backup", Update: true, Theme: true}
	got := strings.Join(cfg.env(), "\n")
	for _, want := range []string{
		"HEXIN_USER=hexin",
		"HEXIN_DESKTOP=full",
		"HEXIN_CONFIGS=backup",
		"HEXIN_UPDATE=1",
		"HEXIN_SNAPSHOT=0",
		"HEXIN_THEME=1",
		"HEXIN_AUR=0",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("environment is missing %q", want)
		}
	}
}

func TestSimulationPlanInstallsTheHexinShell(t *testing.T) {
	var b strings.Builder
	for _, line := range simPlan(config{User: "hexin", Desktop: "full", Configs: "skip"}) {
		b.WriteString(line.text)
		b.WriteString("\n")
	}
	body := b.String()
	for _, want := range []string{"pacman -S", "hyprland", "quickshell", " hexin", "systemctl enable --now NetworkManager"} {
		if !strings.Contains(body, want) {
			t.Errorf("simulation plan is missing %q", want)
		}
	}
	if strings.Contains(body, "hexinagent") {
		t.Error("simulation plan installs a non-existent hexinagent package")
	}
}
