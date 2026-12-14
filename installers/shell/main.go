// Command hexin-shell-installer adds the Hexin desktop to an existing Arch
// Linux install.
//
// The wizard collects choices, then streams the bundled
// hexin-shell-install.sh backend. The backend is compiled into this binary, so
// a single downloaded file is enough to run the installer.
package main

import (
	"flag"
	"fmt"
	"os"

	tea "charm.land/bubbletea/v2"
)

func main() {
	sim := flag.Bool("sim", false, "run the built-in simulation instead of the real backend")
	printBackend := flag.Bool("print-backend", false, "write the embedded backend script to stdout and exit")
	flag.Parse()

	if *printBackend {
		if _, err := os.Stdout.Write(embeddedBackend); err != nil {
			fmt.Fprintln(os.Stderr, "hexin-shell-installer:", err)
			os.Exit(1)
		}
		return
	}

	p := tea.NewProgram(newModel(*sim))
	if _, err := p.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "hexin-shell-installer:", err)
		os.Exit(1)
	}
}
