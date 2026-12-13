package main

import (
	"strings"

	tea "charm.land/bubbletea/v2"
	"github.com/sahilm/fuzzy"
)

// plainText returns the printable text of a key press, or "" for named or
// modified keys (ctrl/alt combos, arrows, enter, ...).
func plainText(msg tea.KeyPressMsg) string {
	if msg.Mod.Contains(tea.ModCtrl) || msg.Mod.Contains(tea.ModAlt) {
		return ""
	}
	t := msg.Text
	if t == "" {
		return ""
	}
	for _, r := range t {
		if r < 0x20 || r == 0x7f {
			return ""
		}
	}
	return t
}

// ── Searchable picker ──────────────────────────────────────────────────────

type picker struct {
	items   []string
	query   string
	idx     []int // filtered → index into items
	matched [][]int
	cur     int
	top     int
}

func newPicker(items []string, def string) picker {
	p := picker{items: items}
	p.refilter()
	for i, it := range items {
		if it == def {
			p.cur = i
			break
		}
	}
	return p
}

func (p *picker) refilter() {
	p.cur, p.top = 0, 0
	p.matched = nil
	if p.query == "" {
		p.idx = make([]int, len(p.items))
		for i := range p.items {
			p.idx[i] = i
		}
		return
	}
	ms := fuzzy.Find(p.query, p.items)
	p.idx = make([]int, len(ms))
	p.matched = make([][]int, len(ms))
	for i, m := range ms {
		p.idx[i] = m.Index
		p.matched[i] = m.MatchedIndexes
	}
}

// selected returns the highlighted item, or "" when nothing matches.
func (p *picker) selected() string {
	if p.cur < 0 || p.cur >= len(p.idx) {
		return ""
	}
	return p.items[p.idx[p.cur]]
}

// setSelected moves the cursor to item (clearing the filter) when present.
func (p *picker) setSelected(item string) {
	p.query = ""
	p.refilter()
	for i, it := range p.items {
		if it == item {
			p.cur = i
			return
		}
	}
}

func (p *picker) move(d int) {
	if len(p.idx) == 0 {
		return
	}
	p.cur += d
	if p.cur < 0 {
		p.cur = 0
	}
	if p.cur > len(p.idx)-1 {
		p.cur = len(p.idx) - 1
	}
}

// key handles one key press; it reports true when Enter chose an item.
func (p *picker) key(msg tea.KeyPressMsg) bool {
	switch k := msg.String(); k {
	case "up":
		p.move(-1)
	case "down":
		p.move(1)
	case "pgup":
		p.move(-8)
	case "pgdown":
		p.move(8)
	case "home":
		p.cur = 0
	case "end":
		p.move(len(p.idx))
	case "enter":
		return p.selected() != ""
	case "backspace":
		if p.query != "" {
			r := []rune(p.query)
			p.query = string(r[:len(r)-1])
			p.refilter()
		}
	case "ctrl+u":
		if p.query != "" {
			p.query = ""
			p.refilter()
		}
	default:
		if t := plainText(msg); t != "" && t != " " {
			p.query += t
			p.refilter()
		}
	}
	return false
}

// window keeps the cursor inside [top, top+rows) and returns the first row.
func (p *picker) window(rows int) int {
	if rows < 1 {
		rows = 1
	}
	if p.cur < p.top {
		p.top = p.cur
	}
	if p.cur >= p.top+rows {
		p.top = p.cur - rows + 1
	}
	if max := len(p.idx) - rows; p.top > max {
		p.top = max
	}
	if p.top < 0 {
		p.top = 0
	}
	return p.top
}

// highlight paints the fuzzy-matched runes of s in yellow.
func highlight(s string, hit []int, base rgb, bold bool) string {
	set := map[int]bool{}
	for _, i := range hit {
		set[i] = true
	}
	var b strings.Builder
	for i, r := range []rune(s) {
		switch {
		case set[i]:
			b.WriteString(paintBold(cYellow, string(r)))
		case bold:
			b.WriteString(paintBold(base, string(r)))
		default:
			b.WriteString(paint(base, string(r)))
		}
	}
	return b.String()
}

// ── Text input ─────────────────────────────────────────────────────────────

type input struct {
	val  string
	mask bool
	max  int
}

func (in *input) key(msg tea.KeyPressMsg) {
	switch msg.String() {
	case "backspace":
		if in.val != "" {
			r := []rune(in.val)
			in.val = string(r[:len(r)-1])
		}
	case "ctrl+u":
		in.val = ""
	default:
		t := plainText(msg)
		if t == "" || (!in.mask && t == " ") {
			return
		}
		if in.max > 0 && len([]rune(in.val))+len([]rune(t)) > in.max {
			return
		}
		in.val += t
	}
}

// view renders the field text with a blinking caret.
func (in input) view(caret bool, width int) string {
	shown := in.val
	if in.mask {
		shown = strings.Repeat("●", len([]rune(in.val)))
	}
	r := []rune(shown)
	if width > 2 && len(r) > width-2 { // keep the tail visible
		r = r[len(r)-(width-2):]
	}
	s := paint(cText, string(r))
	if caret {
		return s + paint(cOrange, "▎")
	}
	return s + " "
}
