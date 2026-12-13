package main

import (
	"fmt"
	"image/color"
	"math"
	"strings"

	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/harmonica"
)

// ── Palette: purple, orange, yellow ────────────────────────────────────────

type rgb struct{ r, g, b float64 }

func hexRGB(h string) rgb {
	var r, g, b int
	_, _ = fmt.Sscanf(strings.TrimPrefix(h, "#"), "%02x%02x%02x", &r, &g, &b)
	return rgb{float64(r), float64(g), float64(b)}
}

func clamp8(f float64) int {
	return int(math.Round(math.Max(0, math.Min(255, f))))
}

func (c rgb) color() color.Color {
	return lipgloss.Color(fmt.Sprintf("#%02x%02x%02x", clamp8(c.r), clamp8(c.g), clamp8(c.b)))
}

func lerp(a, b rgb, t float64) rgb {
	return rgb{a.r + (b.r-a.r)*t, a.g + (b.g-a.g)*t, a.b + (b.b-a.b)*t}
}

// colorAt samples a multi-stop gradient at t in [0,1].
func colorAt(stops []rgb, t float64) rgb {
	if len(stops) == 0 {
		return rgb{}
	}
	if len(stops) == 1 {
		return stops[0]
	}
	t = math.Max(0, math.Min(1, t))
	scaled := t * float64(len(stops)-1)
	i := int(math.Floor(scaled))
	if i >= len(stops)-1 {
		return stops[len(stops)-1]
	}
	return lerp(stops[i], stops[i+1], scaled-float64(i))
}

var (
	cPurple = hexRGB("#8B5CF6")
	cOrange = hexRGB("#FB923C")
	cYellow = hexRGB("#FACC15")
	cText   = hexRGB("#E5E7EB")
	cDim    = hexRGB("#8B8FA3")
	cFaint  = hexRGB("#4B4F63")
	cGreen  = hexRGB("#4ADE80")
	cRed    = hexRGB("#F87171")

	// brand loops back to its start so a moving phase has no visible seam.
	brand = []rgb{cPurple, cOrange, cYellow, cOrange, cPurple}
	// fill is the progress-bar gradient.
	fill = []rgb{cPurple, cOrange, cYellow}
)

func paint(c rgb, s string) string {
	if s == "" {
		return s
	}
	return lipgloss.NewStyle().Foreground(c.color()).Render(s)
}

func paintBold(c rgb, s string) string {
	if s == "" {
		return s
	}
	return lipgloss.NewStyle().Foreground(c.color()).Bold(true).Render(s)
}

// ── Shimmer ────────────────────────────────────────────────────────────────

// shimmerAt maps a wrapping position to a brand colour.
func shimmerAt(t float64) rgb {
	t -= math.Floor(t)
	return colorAt(brand, t)
}

// shimmerText paints s with a travelling gradient. off/total place s inside a
// larger shape (so rows of a wordmark share one diagonal sweep).
func shimmerText(s string, off, total int, phase float64) string {
	if total < 1 {
		total = 1
	}
	var b strings.Builder
	for i, r := range []rune(s) {
		if r == ' ' {
			b.WriteRune(r)
			continue
		}
		t := float64(off+i)/float64(total) - phase
		b.WriteString(lipgloss.NewStyle().Foreground(shimmerAt(t).color()).Bold(true).Render(string(r)))
	}
	return b.String()
}

// ── Springs ────────────────────────────────────────────────────────────────

type spring struct {
	pos, vel, target float64
	sp               harmonica.Spring
}

func newSpring(v float64) spring {
	return spring{pos: v, target: v, sp: harmonica.NewSpring(harmonica.FPS(30), 7.0, 0.82)}
}

func (a *spring) set(target float64) { a.target = target }

func (a *spring) step() {
	if !a.moving() {
		return
	}
	a.pos, a.vel = a.sp.Update(a.pos, a.vel, a.target)
	if math.Abs(a.pos-a.target) < 0.0015 && math.Abs(a.vel) < 0.0015 {
		a.pos, a.vel = a.target, 0
	}
}

func (a *spring) moving() bool {
	return a.pos != a.target || a.vel != 0
}

func (a *spring) frac() float64 { return math.Max(0, math.Min(1, a.pos)) }

// ── Smooth bar ─────────────────────────────────────────────────────────────

var eighths = []string{"", "▏", "▎", "▍", "▌", "▋", "▊", "▉"}

// bar renders a sub-cell-resolution progress bar with a purple→orange→yellow fill.
func bar(width int, frac float64) string {
	if width < 1 {
		return ""
	}
	frac = math.Max(0, math.Min(1, frac))
	units := int(math.Round(frac * float64(width) * 8))
	full, rem := units/8, units%8
	var b strings.Builder
	for i := 0; i < width; i++ {
		t := float64(i) / float64(width)
		switch {
		case i < full:
			b.WriteString(paint(colorAt(fill, t), "█"))
		case i == full && rem > 0:
			b.WriteString(paint(colorAt(fill, t), eighths[rem]))
		default:
			b.WriteString(paint(cFaint, "─"))
		}
	}
	return b.String()
}
