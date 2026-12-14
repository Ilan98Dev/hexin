package main

import (
	"fmt"
	"math"
	"os"
	"strings"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

func (m *model) View() tea.View {
	var out string
	switch m.scr {
	case scrWelcome:
		out = m.viewWelcome()
	case scrWizard:
		out = m.viewWizard()
	case scrInstall:
		out = m.viewInstall()
	default:
		out = m.viewResult()
	}
	v := tea.NewView(out)
	v.AltScreen = true
	v.WindowTitle = "Hexin Setup"
	return v
}

func (m *model) viewWelcome() string {
	cw := m.w // every line is centred across the full terminal width
	var lines []string
	if m.h >= 22 && cw >= 40 {
		for _, l := range m.wordmarkLines() {
			lines = append(lines, center(l, cw))
		}
		sub := "I  N  S  T  A  L  L  E  R"
		lines = append(lines, "", center(paint(cDim, sub), cw))
	} else {
		lines = append(lines, center(m.compactMark()+paint(cDim, " installer"), cw))
	}
	lines = append(lines, "")
	tag := paint(cDim, "Your Arch") + paint(cFaint, " → ") + paint(cPurple, "Hyprland + Quickshell") + paint(cFaint, " · ") + paint(cOrange, "HexinAgent")
	if lipgloss.Width(tag) <= cw {
		lines = append(lines, center(tag, cw))
	} else {
		for _, t := range []string{paint(cDim, "Your Arch →"), paint(cPurple, "Hyprland + Quickshell"), paint(cOrange, "HexinAgent")} {
			lines = append(lines, center(clip(t, cw), cw))
		}
	}
	lines = append(lines, "")
	pw := min(cw-2, 76)
	for _, l := range wordWrap("Turn this existing Arch install into Hexin — no reinstall, your data stays.", pw) {
		lines = append(lines, center(paint(cText, l), cw))
	}
	lines = append(lines, "")
	for i, l := range wordWrap("Nothing changes until you confirm. Configs are backed up before they are replaced.", pw-2) {
		pre := "  "
		if i == 0 {
			pre = paint(cYellow, "● ")
		}
		lines = append(lines, center(pre+paint(cDim, l), cw))
	}
	if os.Geteuid() != 0 {
		lines = append(lines, "")
		for _, l := range wordWrap("Run with sudo so the installer can add the Hexin package repository.", pw) {
			lines = append(lines, center(paint(cDim, l), cw))
		}
	}
	lines = append(lines, "", center(keys(cw, kv{"Enter", "start"}, kv{"q", "quit"}), cw))
	return m.frameAt(m.stagger(lines), lipgloss.Left, lipgloss.Center)
}

func (m *model) header(cw int) []string {
	title := m.compactMark() + paint(cDim, "  installer")
	if m.h < 20 {
		return []string{clip(title, cw)}
	}
	count := fmt.Sprintf(" %d/%d", int(m.step)+1, int(stCount))
	return []string{clip(title, cw), bar(max(4, cw-lipgloss.Width(count)), m.stepBar.pos) + paint(cDim, count), ""}
}

func (m *model) rail(w int) []string {
	out := []string{paint(cDim, "STEPS"), ""}
	for i := step(0); i < stCount; i++ {
		name := stepNames[i]
		var l string
		switch {
		case i < m.step:
			l = " " + paint(cGreen, "✓") + " " + paint(cDim, name)
		case i == m.step:
			l = " " + shimmerText("▸ "+name, 0, 18, m.phase())
		default:
			l = " " + paint(cFaint, "·") + " " + paint(cFaint, name)
		}
		out = append(out, padRight(l, w))
	}
	return out
}

func (m *model) viewWizard() string {
	cw := min(m.w, 100)
	showRail := cw >= 72 && m.h >= 18
	panelW, railW := cw, 22
	if showRail {
		panelW = cw - railW - 2
	}
	body := m.stepBody(panelW - 4)
	panel := strings.Join(box(stepNames[m.step], m.stagger(body), panelW), "\n")
	main := panel
	if showRail {
		main = lipgloss.JoinHorizontal(lipgloss.Top, strings.Join(m.rail(railW), "\n"), "  ", panel)
	}
	lines := append(m.header(cw), main, "", m.hint(cw))
	return m.frame(lines, lipgloss.Top)
}

func (m *model) hint(w int) string {
	nav := kv{"esc", "back"}
	switch m.step {
	case stCheck:
		return keys(w, kv{"enter", "continue"}, kv{"r", "re-run"}, nav)
	case stDesktop, stConfigs:
		return keys(w, kv{"↑↓", "move"}, kv{"1-3", "pick"}, kv{"enter", "select"}, nav)
	case stUser:
		return keys(w, kv{"↑↓", "move"}, kv{"enter", "select"}, nav)
	case stOptions:
		return keys(w, kv{"↑↓", "row"}, kv{"space", "toggle"}, kv{"enter", "next"}, nav)
	default:
		if m.reviewPhase == 0 {
			return keys(w, kv{"←→", "yes/no"}, kv{"enter", "confirm"}, nav)
		}
		return keys(w, kv{"enter", "start installation"}, kv{"esc", "back"})
	}
}

func (m *model) stepBody(iw int) []string {
	switch m.step {
	case stCheck:
		return m.checkLines(iw)
	case stDesktop:
		return m.choiceLines("Pick what Hexin adds to this system.", iw, m.desk, len(desktops),
			func(i int) (string, string) { return desktops[i].name, desktops[i].desc })
	case stUser:
		return m.userLines(iw)
	case stConfigs:
		return m.choiceLines("What should happen to your existing dotfiles?", iw, m.cfgCur, len(cfgModes),
			func(i int) (string, string) { return cfgModes[i].name, cfgModes[i].desc })
	case stOptions:
		return m.optionLines(iw)
	default:
		return m.reviewLines(iw)
	}
}

// ── Step bodies ────────────────────────────────────────────────────────────

func (m *model) checkLines(iw int) []string {
	lines := []string{paint(cDim, "Checking whether this system is ready for Hexin."), ""}
	for _, c := range m.checks {
		var icon string
		switch {
		case !c.done:
			icon = m.spinner()
		case c.st == ckPass:
			icon = paintBold(cGreen, "✓")
		case c.st == ckWarn:
			icon = paintBold(cYellow, "!")
		default:
			icon = paintBold(cRed, "✗")
		}
		name := paint(cText, padRight(c.name, 11))
		detail := ""
		if c.done {
			col := cDim
			if c.st == ckFail {
				col = cRed
			}
			detail = paint(col, c.detail)
		}
		lines = append(lines, clip(icon+" "+name+detail, iw))
	}
	lines = append(lines, "")
	switch {
	case m.errMsg != "":
		lines = append(lines, paint(cRed, "✗ "+m.errMsg))
	case !m.checksDone():
		lines = append(lines, paint(cDim, "Running checks…"))
	case m.checksFailed() > 0:
		lines = append(lines, paint(cRed, fmt.Sprintf("✗ %d check(s) failed — installation cannot continue.", m.checksFailed())))
	default:
		lines = append(lines, paint(cGreen, "✓ ")+paint(cDim, "Ready. Press Enter to continue."))
	}
	if m.sys.Sample && m.checksDone() {
		lines = append(lines, paint(cOrange, "Not a real Arch probe — showing sample data."))
	}
	return lines
}

// choiceLines renders a single-select list with a description under each item.
func (m *model) choiceLines(desc string, iw, cur, n int, item func(int) (string, string)) []string {
	lines := []string{clip(paint(cDim, desc), iw), ""}
	for i := 0; i < n; i++ {
		name, d := item(i)
		sel := i == cur
		label := paint(cDim, name)
		if sel {
			label = paintBold(cYellow, name)
		}
		lines = append(lines, m.mark(sel, i*2)+label)
		for _, l := range wordWrap(d, max(10, iw-2)) {
			lines = append(lines, "  "+paint(cDim, l))
		}
		lines = append(lines, "")
	}
	return lines
}

func (m *model) userLines(iw int) []string {
	lines := []string{clip(paint(cDim, "Whose home directory gets the Hexin setup?"), iw), ""}
	rows := max(3, min(10, m.h-16))
	s, e := visibleRange(m.userCur, len(m.sys.Users), rows)
	for i := s; i < e; i++ {
		sel := i == m.userCur
		c := cDim
		if sel {
			c = cText
		}
		lines = append(lines, m.mark(sel, i-s)+clip(paint(c, m.sys.Users[i]+"   ~/"+m.sys.Users[i]), iw-2))
	}
	lines = append(lines, "")
	for _, l := range wordWrap("Other users and system files are not touched.", iw-2) {
		lines = append(lines, "  "+paint(cDim, l))
	}
	return lines
}

func (m *model) optionLines(iw int) []string {
	lw := 24
	if iw < 46 {
		lw = 16
	}
	type row struct {
		name, desc string
		on, avail  bool
	}
	rows := []row{
		{"Update system first", "Runs pacman -Syu so new packages match your system.", m.update, true},
		{"Safety snapshot", "Btrfs snapshot of / before any change — your undo button.", m.snapshot && m.sys.Btrfs, m.sys.Btrfs},
		{"Hexin login & boot theme", "Hexin splash screen and login screen styling.", m.theme, true},
		{"Install AUR helper (paru)", "Needed for AUR-only Hexin packages.", m.aur, true},
	}
	lines := []string{clip(paint(cDim, "Fine-tune the installation."), iw), ""}
	for i, r := range rows {
		sel := i == m.optRow
		l := paint(cText, padRight(r.name, lw))
		if sel {
			l = paintBold(cYellow, padRight(r.name, lw))
		}
		state := toggle(r.on)
		if !r.avail {
			state = paint(cFaint, "n/a")
		}
		lines = append(lines, m.mark(sel, i)+l+state)
	}
	lines = append(lines, "")
	d := rows[m.optRow]
	text := d.desc
	if !d.avail {
		text = "Not available: / is " + m.sys.FS + ", not Btrfs. Configs are still backed up."
	}
	for _, l := range wordWrap(text, iw-2) {
		lines = append(lines, "  "+paint(cDim, l))
	}
	return lines
}

func (m *model) reviewLines(iw int) []string {
	if m.reviewPhase == 1 {
		lines := []string{paintBold(cYellow, "⚠ Final confirmation"), ""}
		for _, l := range wordWrap("This changes your running system: packages are installed and your login session can switch to Hexin.", iw) {
			lines = append(lines, paint(cText, l))
		}
		tick := ""
		if m.erase.val == "INSTALL" {
			tick = " " + paint(cGreen, "✓")
		}
		lines = append(lines, "", paint(cDim, "Type INSTALL to continue:"),
			paint(cOrange, "› ")+m.erase.view(m.caret(), iw-4)+tick, "")
		if m.errMsg != "" {
			lines = append(lines, paint(cRed, "✗ "+m.errMsg))
		}
		return lines
	}
	tight := m.h < 24
	var lines []string
	kw := 11
	for _, r := range m.summaryRows() {
		lines = append(lines, paint(cDim, padRight(r[0], kw))+clip(paint(cText, r[1]), iw-kw))
	}
	if !tight {
		lines = append(lines, "")
	}
	for i, l := range wordWrap("Your system is modified. Back up anything important first.", iw-2) {
		pre := "  "
		if i == 0 {
			pre = paintBold(cYellow, "⚠ ")
		}
		lines = append(lines, pre+paint(cYellow, l))
	}
	if !tight {
		lines = append(lines, "")
	}
	opt := func(label string, on bool) string {
		if on {
			return shimmerText("▌", 0, 8, m.phase()) + paintBold(cYellow, " "+label+" ")
		}
		return "  " + paint(cDim, label) + " "
	}
	return append(lines, paint(cText, "Install Hexin on this system?  ")+opt("Yes", m.confirmYes)+opt("No", !m.confirmYes))
}

// ── Run + result ───────────────────────────────────────────────────────────

func (m *model) viewInstall() string {
	cw := min(m.w, 100)
	iw := cw - 4
	title := "Installing Hexin"
	if m.simulated {
		title += " (simulation)"
	}
	pct := fmt.Sprintf(" %3d%%", int(math.Round(m.progBar.frac()*100)))
	elapsed := fmtDur(m.now.Sub(m.started))
	stepL := m.spinner() + " " + paintBold(cOrange, m.stepLabel)
	if m.cancelling {
		stepL = m.spinner() + " " + paintBold(cYellow, "Cancelling…")
	}
	gap := max(1, iw-lipgloss.Width(stepL)-len(elapsed))
	lines := []string{
		clip(stepL+strings.Repeat(" ", gap)+paint(cDim, elapsed), iw),
		bar(max(4, iw-len(pct)), m.progBar.pos) + paint(cText, pct),
		"",
	}
	lines = append(lines, logLines(m.log, min(20, max(3, m.h-10)), iw)...)

	out := m.header(cw)
	if m.h >= 20 {
		out = append(out[:1], "")
	}
	out = append(out, box(title, lines, cw)...)
	out = append(out, "", keys(cw, kv{"ctrl+c", "cancel"}))
	return m.frame(out, lipgloss.Top)
}

func (m *model) viewResult() string {
	cw := min(m.w, 100)
	iw := cw - 4
	took := fmtDur(m.finished.Sub(m.started))
	var title string
	var lines []string
	if m.failed {
		title = "Installation failed"
		lines = []string{paintBold(cRed, "✗ The installation did not finish."), ""}
		lines = append(lines, paintAll(cText, wordWrap(m.failMsg, iw))...)
		lines = append(lines, "", paint(cDim, "Last output:"))
		lines = append(lines, logLines(m.log, min(8, max(2, m.h-20)), iw)...)
		lines = append(lines, "")
		for _, l := range wordWrap("The system may be partly installed. Check ~/.hexin-backup and your snapshot if you need to roll back.", iw) {
			lines = append(lines, paint(cDim, l))
		}
	} else {
		title = "Installation complete"
		head := "✓ This system is now Hexin."
		if m.simulated {
			title = "Simulation complete"
			head = "✓ Simulation finished — nothing was changed."
		}
		lines = []string{paintBold(cGreen, clip(head, iw)), ""}
		for _, r := range m.summaryRows() {
			switch r[0] {
			case "Desktop", "User", "Configs", "Snapshot":
				lines = append(lines, paint(cDim, padRight(r[0], 11))+clip(paint(cText, r[1]), iw-11))
			}
		}
		lines = append(lines, "", paint(cDim, "Took "+took+"."))
		if !m.simulated {
			for _, l := range wordWrap("Log out and pick the Hexin (Hyprland) session, or reboot.", iw) {
				lines = append(lines, paint(cDim, l))
			}
		}
	}
	out := append(m.header(cw)[:1], "")
	out = append(out, box(title, m.stagger(lines), cw)...)
	out = append(out, "", keys(cw, kv{"enter", "exit"}, kv{"q", "exit"}))
	return m.frame(out, lipgloss.Top)
}
