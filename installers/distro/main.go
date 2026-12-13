// Command hexin-installer is the terminal installer for Hexin.
//
// It collects a configuration through a wizard, then either streams the output
// of ./hexin-install.sh (when present) or runs a built-in simulation. It never
// runs destructive disk commands itself.
package main

import (
	"flag"
	"fmt"
	"os"

	tea "charm.land/bubbletea/v2"
)

func main() {
	sim := flag.Bool("sim", false, "always run the built-in simulation, even if ./hexin-install.sh exists")
	flag.Parse()

	p := tea.NewProgram(newModel(*sim))
	if _, err := p.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "hexin-installer:", err)
		os.Exit(1)
	}
}
