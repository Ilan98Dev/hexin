// Command hexin-convert converts an existing Arch Linux install to Hexin.
//
// It inspects the system, collects choices through a wizard, then either
// streams the output of ./hexin-convert.sh (when present) or runs a built-in
// simulation. It never modifies the system itself.
package main

import (
	"flag"
	"fmt"
	"os"

	tea "charm.land/bubbletea/v2"
)

func main() {
	sim := flag.Bool("sim", false, "always run the built-in simulation, even if ./hexin-convert.sh exists")
	flag.Parse()

	p := tea.NewProgram(newModel(*sim))
	if _, err := p.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "hexin-convert:", err)
		os.Exit(1)
	}
}
