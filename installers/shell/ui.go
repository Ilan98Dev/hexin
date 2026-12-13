package main

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"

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

func toggle(on bool) string {
	if on {
		return paintBold(cGreen, "● ON ")
	}
	return paint(cDim, "○ OFF")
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
		}
		out = append(out, clip(paint(c, l), iw))
	}
	return out
}
