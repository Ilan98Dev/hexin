package main

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

func itoa(n int) string { return strconv.Itoa(n) }

// ── Text helpers (all width-safe) ──────────────────────────────────────────

// clip truncates (never wraps) a single styled line to w cells.
func clip(s string, w int) string {
	if w < 1 {
		return ""
	}
	if lipgloss.Width(s) <= w {
		return s
	}
	return lipgloss.NewStyle().MaxWidth(w).Render(s)
}

func padRight(s string, w int) string {
	s = clip(s, w)
	if n := w - lipgloss.Width(s); n > 0 {
		s += strings.Repeat(" ", n)
	}
	return s
}

func center(s string, w int) string {
	if n := (w - lipgloss.Width(s)) / 2; n > 0 {
		return strings.Repeat(" ", n) + s
	}
	return s
}

// wordWrap wraps plain text to w cells; over-long words are hard-split.
func wordWrap(s string, w int) []string {
	if w < 4 {
		w = 4
	}
	var out []string
	for _, para := range strings.Split(s, "\n") {
		line := ""
		for _, word := range strings.Fields(para) {
			for len([]rune(word)) > w {
				r := []rune(word)
				if line != "" {
					out = append(out, line)
					line = ""
				}
				out = append(out, string(r[:w]))
				word = string(r[w:])
			}
			switch {
			case line == "":
				line = word
			case len([]rune(line))+1+len([]rune(word)) <= w:
				line += " " + word
			default:
				out = append(out, line)
				line = word
			}
		}
		out = append(out, line)
	}
	return out
}

func paintAll(c rgb, lines []string) []string {
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = paint(c, l)
	}
	return out
}

type kv [2]string

// keys renders "key action · key action" hints, dropping trailing hints that
// do not fit in w.
func keys(w int, items ...kv) string {
	sep := paint(cFaint, " · ")
	var s string
	for i, it := range items {
		part := paintBold(cOrange, it[0]) + " " + paint(cDim, it[1])
		next := part
		if i > 0 {
			next = s + sep + part
		}
		if lipgloss.Width(next) > w {
			break
		}
		s = next
	}
	return s
}

func fmtDur(d time.Duration) string {
	s := int(d.Round(time.Second).Seconds())
	if s >= 60 {
		return fmt.Sprintf("%dm%02ds", s/60, s%60)
	}
	return fmt.Sprintf("%ds", s)
}

// box draws a rounded panel exactly w cells wide.
func box(title string, lines []string, w int) []string {
	if w < 8 {
		w = 8
	}
	inner := w - 4
	bc := func(s string) string { return paint(cPurple, s) }
	var top string
	if title == "" {
		top = bc("╭" + strings.Repeat("─", w-2) + "╮")
	} else {
		t := clip(title, inner-2)
		top = bc("╭─ ") + paintBold(cOrange, t) + bc(" "+strings.Repeat("─", max(0, w-lipgloss.Width(t)-5))+"╮")
	}
	out := []string{top}
	for _, l := range lines {
		out = append(out, bc("│ ")+padRight(l, inner)+bc(" │"))
	}
	return append(out, bc("╰"+strings.Repeat("─", w-2)+"╯"))
}

// ── Wordmark ───────────────────────────────────────────────────────────────

var glyphs = map[rune][5]string{
	'H': {"█   █", "█   █", "█████", "█   █", "█   █"},
	'E': {"█████", "█    ", "████ ", "█    ", "█████"},
	'X': {"█   █", " █ █ ", "  █  ", " █ █ ", "█   █"},
	'I': {"█████", "  █  ", "  █  ", "  █  ", "█████"},
	'N': {"█   █", "██  █", "█ █ █", "█  ██", "█   █"},
}

var wordmark = func() []string {
	rows := make([]string, 5)
	for i, r := range "HEXIN" {
		for y := 0; y < 5; y++ {
			if i > 0 {
				rows[y] += "  "
			}
			rows[y] += glyphs[r][y]
		}
	}
	return rows
}()

func (m *model) wordmarkLines() []string {
	w := lipgloss.Width(wordmark[0])
	out := make([]string, len(wordmark))
	for y, row := range wordmark {
		out[y] = shimmerText(row, y*3, w+12, m.phase())
	}
	return out
}

func (m *model) compactMark() string {
	return shimmerText("◆ HEXIN", 0, 10, m.phase())
}

// ── Motion helpers ─────────────────────────────────────────────────────────

// stagger reveals lines one after another, each sliding in from the left.
func (m *model) stagger(lines []string) []string {
	n := len(lines)
	if n == 0 || !m.revealing() {
		return lines
	}
	per := 35 * time.Millisecond
	if c := 350 * time.Millisecond / time.Duration(n); c < per {
		per = c
	}
	slide := 180 * time.Millisecond
	el := m.now.Sub(m.reveal)
	out := make([]string, n)
	for i, l := range lines {
		age := el - time.Duration(i)*per
		switch {
		case age < 0:
			out[i] = ""
		case age < slide:
			shift := int(math.Round((1 - float64(age)/float64(slide)) * 5))
			out[i] = strings.Repeat(" ", shift) + l
		default:
			out[i] = l
		}
	}
	return out
}

// mark is the shimmering ▌ selection indicator.
func (m *model) mark(on bool, row int) string {
	if !on {
		return "  "
	}
	return shimmerText("▌", row*3, 24, m.phase()) + " "
}

func (m *model) spinner() string {
	frames := []string{"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"}
	return shimmerText(frames[(m.now.UnixMilli()/80)%int64(len(frames))], 0, 1, m.phase())
}

func visibleRange(cur, n, rows int) (int, int) {
	if rows < 1 {
		rows = 1
	}
	start := 0
	if cur >= rows {
		start = cur - rows + 1
	}
	return start, min(n, start+rows)
}

// frame clamps to the terminal (no wrap, no shear) and positions the block.
func (m *model) frame(lines []string, v lipgloss.Position) string {
	return m.frameAt(lines, lipgloss.Center, v)
}

// frameAt is frame with an explicit horizontal anchor. Screens whose lines are
// already centred across the full terminal width pass lipgloss.Left so the
// block is not centred a second time (which would shift it right).
func (m *model) frameAt(lines []string, h, v lipgloss.Position) string {
	s := lipgloss.NewStyle().MaxWidth(m.w).MaxHeight(m.h).Render(strings.Join(lines, "\n"))
	return lipgloss.Place(m.w, m.h, h, v, s)
}

// ── View ───────────────────────────────────────────────────────────────────

func (m *model) View() tea.View {
	if m.w > 0 && m.h > 0 && (m.w < minWidth || m.h < minHeight) {
		body := paintBold(cYellow, "Terminal too small") + "\n\n" +
			paint(cDim, fmt.Sprintf("need at least %d×%d — this window is %d×%d", minWidth, minHeight, m.w, m.h))
		v := tea.NewView(lipgloss.Place(m.w, m.h, lipgloss.Center, lipgloss.Center, body))
		v.AltScreen = true
		v.WindowTitle = "Hexin Installer"
		return v
	}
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
	v.WindowTitle = "Hexin Installer"
	return v
}

func (m *model) viewWelcome() string {
	cw := m.w // every line is centred across the full terminal width
	var lines []string
	if m.h >= 22 && cw >= 40 {
		for _, l := range m.wordmarkLines() {
			lines = append(lines, center(l, cw))
		}
	} else {
		lines = append(lines, center(m.compactMark(), cw))
	}
	lines = append(lines, "")
	tag := paint(cDim, "Arch-based") + paint(cFaint, " · ") + paint(cPurple, "Hyprland + Quickshell") + paint(cFaint, " · ") + paint(cOrange, "HexinAgent")
	if lipgloss.Width(tag) <= cw {
		lines = append(lines, center(tag, cw))
	} else {
		for _, t := range []string{paint(cDim, "Arch-based"), paint(cPurple, "Hyprland + Quickshell"), paint(cOrange, "HexinAgent")} {
			lines = append(lines, center(clip(t, cw), cw))
		}
	}
	lines = append(lines, "")
	pw := min(cw-2, 76) // wide enough that the pitch and safety note stay on one line each
	for _, l := range wordWrap("A fully configured desktop on a Btrfs base, installed in a few minutes.", pw) {
		lines = append(lines, center(paint(cText, l), cw))
	}
	lines = append(lines, "")
	for i, l := range wordWrap("Nothing is written to disk until you confirm on the final screen.", pw-2) {
		pre := "  "
		if i == 0 {
			pre = paint(cYellow, "● ")
		}
		lines = append(lines, center(pre+paint(cDim, l), cw))
	}
	if !m.forceSim && m.h >= 30 && cw >= 44 && len(m.checks) > 0 {
		lines = append(lines, "")
		var parts []string
		for _, c := range m.checks {
			glyph := paint(cGreen, "✓")
			if !c.ok {
				glyph = paint(cRed, "✗")
			}
			parts = append(parts, glyph+" "+paint(cDim, c.name))
		}
		var cur string
		for _, part := range parts {
			next := part
			if cur != "" {
				next = cur + paint(cFaint, "  ·  ") + part
			}
			if lipgloss.Width(next) > pw {
				lines = append(lines, center(cur, cw))
				cur = part
			} else {
				cur = next
			}
		}
		if cur != "" {
			lines = append(lines, center(cur, cw))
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
	if m.h < 22 {
		return []string{clip(title, cw), bar(max(4, cw-lipgloss.Width(count)), m.stepBar.pos) + paint(cDim, count)}
	}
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

func (m *model) listRows() int { return min(14, max(3, m.h-11)) }

func (m *model) viewWizard() string {
	cw := min(m.w, 100)
	showRail := cw >= 72 && m.h >= 18
	panelW := cw
	railW := 22
	if showRail {
		panelW = cw - railW - 2
	}
	iw := panelW - 4

	body := m.stepBody(iw)
	panel := strings.Join(box(stepNames[m.step], m.stagger(body), panelW), "\n")
	main := panel
	if showRail {
		main = lipgloss.JoinHorizontal(lipgloss.Top, strings.Join(m.rail(railW), "\n"), "  ", panel)
	}
	lines := m.header(cw)
	lines = append(lines, main)
	if m.h >= 22 {
		lines = append(lines, "")
	}
	lines = append(lines, m.hint(cw))
	return m.frame(lines, lipgloss.Top)
}

func (m *model) hint(w int) string {
	nav := kv{"esc", "back"}
	switch m.step {
	case stKeymap, stTimezone, stLocale:
		return keys(w, kv{"type", "filter"}, kv{"↑↓", "move"}, kv{"enter", "select"}, nav)
	case stDisk:
		return keys(w, kv{"↑↓", "move"}, kv{"enter", "select"}, nav)
	case stLayout:
		return keys(w, kv{"↑↓", "row"}, kv{"←→", "adjust"}, kv{"space", "toggle"}, kv{"enter", "next"}, nav)
	case stLuksPass:
		return keys(w, kv{"tab", "switch field"}, kv{"enter", "next"}, nav)
	case stGpu:
		return keys(w, kv{"↑↓", "move"}, kv{"1-5", "pick"}, kv{"enter", "select"}, nav)
	case stExtras:
		return keys(w, kv{"space", "toggle"}, kv{"enter", "next"}, nav)
	case stPass:
		return keys(w, kv{"tab", "switch field"}, kv{"enter", "next"}, nav)
	case stReview:
		if m.reviewPhase == 0 {
			return keys(w, kv{"←→", "yes/no"}, kv{"enter", "confirm"}, nav)
		}
		return keys(w, kv{"enter", "start install"}, kv{"esc", "back"})
	}
	return keys(w, kv{"enter", "next"}, nav)
}

// ── Step bodies ────────────────────────────────────────────────────────────

func (m *model) stepBody(iw int) []string {
	switch m.step {
	case stKeymap:
		return m.pickerLines(&m.keymaps, "Choose your keyboard layout.", iw)
	case stTimezone:
		return m.pickerLines(&m.zones, "Choose your timezone.", iw)
	case stLocale:
		return m.pickerLines(&m.locales, "Choose the system locale.", iw)
	case stDisk:
		return m.diskLines(iw)
	case stLayout:
		return m.layoutLines(iw)
	case stLuksPass:
		return m.luksLines(iw)
	case stGpu:
		return m.gpuLines()
	case stExtras:
		return m.extrasLines(iw)
	case stHost:
		return m.textLines("Name this machine on the network.", &m.host, "lowercase letters, digits, hyphens", validHost, iw)
	case stUser:
		return m.textLines("Create the administrator account (sudo).", &m.user, "lowercase letters, digits, _ and -", validUser, iw)
	case stPass:
		return m.passLines(iw)
	default:
		return m.reviewLines(iw)
	}
}

func (m *model) pickerLines(p *picker, desc string, iw int) []string {
	rows := m.listRows()
	top := p.window(rows)
	lines := []string{
		clip(paint(cDim, desc), iw),
		paint(cOrange, "Search ") + paint(cText, p.query) + paint(cOrange, map[bool]string{true: "▎", false: " "}[m.caret()]),
		"",
	}
	end := min(len(p.idx), top+rows)
	for i := top; i < end; i++ {
		sel := i == p.cur
		base := cDim
		if sel {
			base = cText
		}
		var hit []int
		if p.matched != nil {
			hit = p.matched[i]
		}
		name := clip(highlight(p.items[p.idx[i]], hit, base, sel), iw-2)
		lines = append(lines, m.mark(sel, i-top)+name)
	}
	if len(p.idx) == 0 {
		lines = append(lines, paint(cRed, "  no matches"))
	}
	for len(lines) < 3+rows {
		lines = append(lines, "")
	}
	return append(lines, paint(cDim, fmt.Sprintf("%d / %d", len(p.idx), len(p.items))))
}

func (m *model) diskLines(iw int) []string {
	lines := []string{paint(cDim, "Choose the disk Hexin is installed on."), ""}
	rows := max(3, min(10, m.h-16))
	s, e := visibleRange(m.diskCur, len(m.disks), rows)
	for i := s; i < e; i++ {
		sel := i == m.diskCur
		c := cDim
		if sel {
			c = cText
		}
		lines = append(lines, m.mark(sel, i-s)+clip(paint(c, m.disks[i].label()), iw-2))
	}
	lines = append(lines, "")
	if m.errMsg != "" {
		for _, l := range wordWrap(m.errMsg, iw-2) {
			lines = append(lines, paint(cRed, "✗ "+l))
		}
		lines = append(lines, "")
	}
	if m.diskSample {
		for _, l := range wordWrap("No block devices were probed (not a Linux live environment), so sample disks are shown.", iw-2) {
			lines = append(lines, paint(cOrange, l))
		}
	}
	note := "The selected disk is erased in the final step."
	if m.simulation() {
		note = "Simulation only: the selected disk is not touched, so mounted disks are selectable."
	}
	for i, l := range wordWrap(note, iw-2) {
		pre := "  "
		if i == 0 {
			pre = paint(cYellow, "⚠ ")
		}
		lines = append(lines, pre+paint(cDim, l))
	}
	return lines
}

func toggle(on bool) string {
	if on {
		return paintBold(cGreen, "● ON ")
	}
	return paint(cDim, "○ OFF")
}

func (m *model) layoutLines(iw int) []string {
	lw := 18
	if iw < 46 {
		lw = 12
	}
	barW := max(6, min(24, iw-2-lw-9))
	swapLabel := "off"
	if m.swap > 0 {
		swapLabel = itoa(m.swap) + " GiB"
	}
	label := func(s string, on bool) string {
		if on {
			return paintBold(cYellow, padRight(s, lw))
		}
		return paint(cText, padRight(s, lw))
	}
	lines := []string{
		paint(cDim, "Tune the Btrfs layout."), "",
		m.mark(m.layRow == 0, 0) + label("Swapfile", m.layRow == 0) + bar(barW, m.swapBar.pos) + " " + paint(cOrange, swapLabel),
		m.mark(m.layRow == 1, 1) + label("LUKS encryption", m.layRow == 1) + toggle(m.luks),
		m.mark(m.layRow == 2, 2) + label("Btrfs snapshots", m.layRow == 2) + toggle(m.snaps),
		"", paint(cDim, "Subvolumes"),
	}
	subs := [][2]string{{"@", "/"}, {"@home", "/home"}, {"@log", "/var/log"}, {"@pkg", "/var/cache/pacman/pkg"}}
	if m.snaps {
		subs = append(subs, [2]string{"@snapshots", "/.snapshots"})
	}
	for _, s := range subs {
		lines = append(lines, "  "+paint(cPurple, padRight(s[0], 11))+paint(cDim, s[1]))
	}
	return lines
}

func (m *model) textLines(desc string, in *input, rule string, valid func(string) string, iw int) []string {
	lines := []string{clip(paint(cDim, desc), iw), "", paint(cOrange, "› ") + in.view(m.caret(), iw-2), ""}
	switch e := valid(in.val); {
	case m.errMsg != "":
		lines = append(lines, paint(cRed, "✗ ")+paint(cRed, m.errMsg))
	case in.val != "" && e != "":
		lines = append(lines, paint(cYellow, "! ")+paint(cDim, e))
	case in.val != "":
		lines = append(lines, paint(cGreen, "✓ ")+paint(cDim, "looks good"))
	default:
		lines = append(lines, paint(cDim, rule))
	}
	return lines
}

func (m *model) passLines(iw int) []string {
	field := func(i int, name string, in *input) string {
		sel := m.passFocus == i
		l := paint(cText, padRight(name, 9))
		if sel {
			l = paintBold(cYellow, padRight(name, 9))
		}
		return m.mark(sel, i) + l + in.view(sel && m.caret(), iw-13)
	}
	score := passScore(m.pass.val)
	names := []string{"—", "weak", "fair", "good", "strong"}
	cols := []rgb{cDim, cRed, cOrange, cYellow, cGreen}
	lines := []string{
		clip(paint(cDim, "Password for "+m.user.val+" (also used for sudo)."), iw), "",
		field(0, "Password", &m.pass),
		field(1, "Confirm", &m.pass2),
		"",
		"  " + paint(cDim, padRight("Strength", 9)) + bar(14, m.passBar.pos) + " " + paint(cols[score], names[score]),
		"",
	}
	switch e := validPass(m.pass.val); {
	case m.errMsg != "":
		lines = append(lines, paint(cRed, "✗ "+m.errMsg))
	case m.pass.val != "" && e != "":
		lines = append(lines, paint(cYellow, "! ")+paint(cDim, e))
	case m.pass2.val != "" && m.pass.val != m.pass2.val:
		lines = append(lines, paint(cYellow, "! ")+paint(cDim, "passwords do not match yet"))
	case m.pass.val != "" && m.pass.val == m.pass2.val:
		lines = append(lines, paint(cGreen, "✓ ")+paint(cDim, "passwords match"))
	default:
		lines = append(lines, paint(cDim, "at least 8 characters"))
	}
	return lines
}

func (m *model) luksLines(iw int) []string {
	field := func(i int, name string, in *input) string {
		sel := m.luksFocus == i
		l := paint(cText, padRight(name, 11))
		if sel {
			l = paintBold(cYellow, padRight(name, 11))
		}
		return m.mark(sel, i) + l + in.view(sel && m.caret(), iw-15)
	}
	score := passScore(m.luksPass.val)
	names := []string{"—", "weak", "fair", "good", "strong"}
	cols := []rgb{cDim, cRed, cOrange, cYellow, cGreen}
	lines := []string{
		clip(paint(cDim, "Passphrase that unlocks the disk at boot. It cannot be recovered."), iw), "",
		field(0, "Passphrase", &m.luksPass),
		field(1, "Confirm", &m.luksPass2),
		"",
		"  " + paint(cDim, padRight("Strength", 11)) + bar(14, m.luksBar.pos) + " " + paint(cols[score], names[score]),
		"",
	}
	switch e := validPass(m.luksPass.val); {
	case m.errMsg != "":
		lines = append(lines, paint(cRed, "✗ "+m.errMsg))
	case m.luksPass.val != "" && e != "":
		lines = append(lines, paint(cYellow, "! ")+paint(cDim, e))
	case m.luksPass2.val != "" && m.luksPass.val != m.luksPass2.val:
		lines = append(lines, paint(cYellow, "! ")+paint(cDim, "passphrases do not match yet"))
	case m.luksPass.val != "" && m.luksPass.val == m.luksPass2.val:
		lines = append(lines, paint(cGreen, "✓ ")+paint(cDim, "passphrases match"))
	default:
		lines = append(lines, paint(cDim, "at least 8 characters"))
	}
	return lines
}

func (m *model) gpuLines() []string {
	lines := []string{paint(cDim, "Pick the graphics driver for this machine."), ""}
	if m.gpuDetected != "auto" {
		lines = append(lines, paint(cDim, "Detected: ")+paint(cText, gpus[gpuIndex(m.gpuDetected)].name), "")
	}
	for i, g := range gpus {
		sel := i == m.gpu
		name := paint(cDim, g.name)
		if sel {
			name = paintBold(cYellow, g.name)
		}
		lines = append(lines, m.mark(sel, i*2)+name, "  "+paint(cDim, g.desc), "")
	}
	return lines
}

func (m *model) extrasLines(iw int) []string {
	lines := []string{
		paint(cDim, "Optional extras. You can change any of this after installation."), "",
		m.mark(true, 0) + paint(cText, padRight("AUR packages", 18)) + toggle(m.aur),
	}
	for _, l := range wordWrap("zen-browser, the Bibata cursor theme and adw-gtk3. Needs an AUR helper or prebuilt packages on the ISO.", iw-2) {
		lines = append(lines, "  "+paint(cDim, l))
	}
	lines = append(lines, "")
	for _, l := range wordWrap("Skip this if the ISO already ships those packages; the desktop still works without them.", iw-2) {
		lines = append(lines, paint(cDim, l))
	}
	return lines
}

func (m *model) reviewLines(iw int) []string {
	dev := m.disks[m.diskCur].dev
	if m.reviewPhase == 1 {
		lines := []string{paintBold(cRed, "⚠ Final confirmation"), ""}
		for _, l := range wordWrap("Everything on "+dev+" will be permanently erased. This cannot be undone.", iw) {
			lines = append(lines, paint(cText, l))
		}
		tick := ""
		if m.erase.val == "ERASE" {
			tick = " " + paint(cGreen, "✓")
		}
		lines = append(lines, "", paint(cDim, "Type ERASE to continue:"),
			paint(cOrange, "› ")+m.erase.view(m.caret(), iw-4)+tick, "")
		if m.errMsg != "" {
			lines = append(lines, paint(cRed, "✗ "+m.errMsg))
		}
		return lines
	}
	tight := m.h < 26
	var lines []string
	kw := 11
	for _, r := range m.summaryRows() {
		lines = append(lines, paint(cDim, padRight(r[0], kw))+clip(paint(cText, r[1]), iw-kw))
	}
	if !tight {
		lines = append(lines, "")
	}
	for i, l := range wordWrap("ALL DATA on "+dev+" WILL BE ERASED.", iw-2) {
		pre := "  "
		if i == 0 {
			pre = paintBold(cRed, "⚠ ")
		}
		lines = append(lines, pre+paintBold(cRed, l))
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
	return append(lines, paint(cText, "Proceed with installation?  ")+opt("Yes", m.confirmYes)+opt("No", !m.confirmYes))
}

// ── Install ────────────────────────────────────────────────────────────────

func (m *model) viewInstall() string {
	cw := min(m.w, 100)
	iw := cw - 4
	title := "Installing Hexin"
	if m.simulated {
		title += " (simulation)"
	}
	pct := fmt.Sprintf(" %3d%%", int(math.Round(m.progBar.frac()*100)))
	elapsed := fmtDur(m.now.Sub(m.started))
	step := m.spinner() + " " + paintBold(cOrange, m.stepLabel)
	if m.cancelling {
		step = m.spinner() + " " + paintBold(cYellow, "Cancelling…")
	}
	gap := max(1, iw-lipgloss.Width(step)-len(elapsed))
	lines := []string{
		clip(step+strings.Repeat(" ", gap)+paint(cDim, elapsed), iw),
		bar(max(4, iw-len(pct)), m.progBar.pos) + paint(cText, pct),
		"",
	}
	n := min(20, max(3, m.h-10))
	lines = append(lines, logLines(m.log, n, iw)...)

	out := m.header(cw)
	if m.h >= 20 {
		out = out[:min(1, len(out))]
		out = append(out, "")
	}
	out = append(out, box(title, lines, cw)...)
	out = append(out, "", keys(cw, kv{"ctrl+c", "cancel"}))
	return m.frame(out, lipgloss.Top)
}

// logLines returns exactly n lines: the newest at the bottom, older ones fading.
func logLines(log []string, n, iw int) []string {
	tail := log
	if len(tail) > n {
		tail = tail[len(tail)-n:]
	}
	out := make([]string, 0, n)
	for i := 0; i < n-len(tail); i++ {
		out = append(out, "")
	}
	for i, l := range tail {
		age := float64(len(tail)-1-i) / float64(max(1, n-1))
		c := lerp(cText, cFaint, math.Min(1, age*0.85))
		if strings.HasPrefix(l, "▸ ") {
			c = lerp(cYellow, cFaint, math.Min(1, age*0.85))
		} else if strings.HasPrefix(l, "⚠ ") {
			c = lerp(cOrange, cFaint, math.Min(1, age*0.85))
		} else if strings.HasPrefix(l, "✗ ") {
			c = lerp(cRed, cFaint, math.Min(1, age*0.85))
		}
		out = append(out, clip(paint(c, l), iw))
	}
	return out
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
		lines = append(lines, logLines(m.log, min(8, max(2, m.h-18)), iw)...)
		lines = append(lines, "", paint(cDim, "Fix the problem and run the installer again."))
	} else {
		title = "Installation complete"
		head := "✓ Hexin is installed."
		if m.simulated {
			title = "Simulation complete"
			head = "✓ Simulation finished — nothing was written to disk."
		}
		lines = []string{paintBold(cGreen, clip(head, iw)), ""}
		for _, r := range m.summaryRows() {
			switch r[0] {
			case "Disk", "Hostname", "User":
				lines = append(lines, paint(cDim, padRight(r[0], 11))+clip(paint(cText, r[1]), iw-11))
			}
		}
		lines = append(lines, "", paint(cDim, "Took "+took+"."))
		if !m.simulated {
			lines = append(lines, paint(cDim, "Remove the installation media, then reboot."))
		}
	}
	out := append(m.header(cw)[:1], "")
	out = append(out, box(title, m.stagger(lines), cw)...)
	out = append(out, "", keys(cw, kv{"enter", "exit"}, kv{"q", "exit"}))
	return m.frame(out, lipgloss.Top)
}
