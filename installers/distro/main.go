// Command hexin-installer is the terminal installer for Hexin.
//
// It collects a configuration through a wizard, then streams the bundled
// hexin-install.sh backend (or an external HEXIN_BACKEND). The backend is
// compiled into this binary, so the live ISO only needs hexin-installer and its
// payload.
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
			fmt.Fprintln(os.Stderr, "hexin-installer:", err)
			os.Exit(1)
		}
		return
	}

	p := tea.NewProgram(newModel(*sim))
	if _, err := p.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "hexin-installer:", err)
		os.Exit(1)
	}
}
