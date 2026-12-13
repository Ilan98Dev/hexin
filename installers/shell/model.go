package main

import (
	"context"
	"time"

	tea "charm.land/bubbletea/v2"
)

type screen int

const (
	scrWelcome screen = iota
	scrWizard
	scrInstall
	scrResult
)

type step int

const (
	stCheck step = iota
	stDesktop
	stUser
	stConfigs
	stOptions
	stReview
	stCount
)

var stepNames = [stCount]string{
	"System check", "Desktop profile", "Target user", "Existing configs", "Options", "Review",
}

const (
	tickActive = 33 * time.Millisecond
	tickIdle   = 100 * time.Millisecond
	revealSpan = 700 * time.Millisecond
)

type tickMsg time.Time

func tickCmd(d time.Duration) tea.Cmd {
	return tea.Tick(d, func(t time.Time) tea.Msg { return tickMsg(t) })
}

// checkMsg carries one finished preflight check. gen discards stale reruns.
type checkMsg struct {
	i   int
	gen int
	c   check
}

type model struct {
	w, h     int
	now, t0  time.Time
	scr      screen
	step     step
	reveal   time.Time
	forceSim bool

	stepBar, progBar spring

	sys     sysinfo
	checks  []check
	chkGen  int
	desk    int
	userCur int
	cfgCur  int

	update, snapshot, theme, aur bool
	optRow                       int

	confirmYes  bool
	reviewPhase int
	erase       input
	errMsg      string

	events     chan installEvent
	cancel     context.CancelFunc
	cancelling bool
	log        []string
	stepLabel  string
	progress   float64
	started    time.Time
	finished   time.Time
	failed     bool
	failMsg    string
	simulated  bool
}

func newModel(forceSim bool) *model {
	now := time.Now()
	sys := probeSystem()
	if len(sys.Users) == 0 {
		sys.Users = []string{"root"}
	}
	return &model{
		w: 80, h: 24, now: now, t0: now, reveal: now, forceSim: forceSim,
		stepBar: newSpring(0), progBar: newSpring(0),
		sys: sys, checks: freshChecks(),
		update: true, snapshot: sys.Btrfs, theme: true,
		erase: input{max: 12},
	}
}

func freshChecks() []check {
	cs := make([]check, len(checkNames))
	for i, n := range checkNames {
		cs[i] = check{name: n}
	}
	return cs
}

func (m *model) Init() tea.Cmd { return tickCmd(tickActive) }

// ── Preflight ──────────────────────────────────────────────────────────────

// startChecks runs every check concurrently, staggered so the list resolves
// one row at a time. Checks only read system state.
func (m *model) startChecks() tea.Cmd {
	m.chkGen++
	m.checks = freshChecks()
	gen, sys := m.chkGen, m.sys
	cmds := make([]tea.Cmd, len(checkNames))
	for i := range checkNames {
		i := i
		cmds[i] = func() tea.Msg {
			time.Sleep(time.Duration(250+i*260) * time.Millisecond)
			return checkMsg{i: i, gen: gen, c: runCheck(i, sys)}
		}
	}
	return tea.Batch(cmds...)
}

func (m *model) checksDone() bool {
	for _, c := range m.checks {
		if !c.done {
			return false
		}
	}
	return true
}

func (m *model) checksFailed() int {
	n := 0
	for _, c := range m.checks {
		if c.st == ckFail {
			n++
		}
	}
	return n
}

// ── Animation state ────────────────────────────────────────────────────────

func (m *model) revealing() bool { return m.now.Sub(m.reveal) < revealSpan }

func (m *model) animating() bool {
	return m.stepBar.moving() || m.progBar.moving() || m.revealing() ||
		m.scr == scrInstall || (m.scr == scrWizard && m.step == stCheck && !m.checksDone())
}

func (m *model) startReveal() { m.reveal = m.now }

func (m *model) phase() float64 {
	return float64(m.now.Sub(m.t0).Milliseconds()%4200) / 4200.0
}

func (m *model) caret() bool { return (m.now.UnixMilli()/530)%2 == 0 }

// ── Navigation ─────────────────────────────────────────────────────────────

func (m *model) goStep(s step) {
	m.step, m.errMsg = s, ""
	m.reviewPhase, m.confirmYes = 0, false
	m.erase.val = ""
	m.stepBar.set(float64(s) / float64(stCount-1))
	m.startReveal()
}

func (m *model) next() {
	if m.step < stCount-1 {
		m.goStep(m.step + 1)
	}
}

func (m *model) back() {
	if m.step == stCheck {
		m.scr = scrWelcome
		m.startReveal()
		return
	}
	m.goStep(m.step - 1)
}

func (m *model) cfg() config {
	return config{
		User: m.sys.Users[m.userCur], Desktop: desktops[m.desk].id, Configs: cfgModes[m.cfgCur].id,
		Update: m.update, Snapshot: m.snapshot && m.sys.Btrfs, Theme: m.theme, AUR: m.aur,
	}
}

// ── Update ─────────────────────────────────────────────────────────────────

func (m *model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.w, m.h = msg.Width, msg.Height

	case tickMsg:
		m.now = time.Time(msg)
		m.stepBar.step()
		m.progBar.step()
		d := tickIdle
		if m.animating() {
			d = tickActive
		}
		return m, tickCmd(d)

	case checkMsg:
		if msg.gen == m.chkGen && msg.i < len(m.checks) {
			m.checks[msg.i] = msg.c
		}

	case installEvent:
		return m, m.onInstall(msg)

	case tea.KeyPressMsg:
		if msg.String() == "ctrl+c" {
			if m.scr == scrInstall {
				if m.cancel != nil && !m.cancelling {
					m.cancelling = true
					m.cancel()
				}
				return m, nil
			}
			return m, tea.Quit
		}
		switch m.scr {
		case scrWelcome:
			switch msg.String() {
			case "enter":
				m.scr = scrWizard
				m.goStep(stCheck)
				return m, m.startChecks()
			case "q", "esc":
				return m, tea.Quit
			}
		case scrWizard:
			return m, m.wizardKey(msg)
		case scrResult:
			switch msg.String() {
			case "enter", "q", "esc":
				return m, tea.Quit
			}
		}
	}
	return m, nil
}

func cycle(cur, n, d int) int { return (cur + n + d) % n }

func (m *model) wizardKey(msg tea.KeyPressMsg) tea.Cmd {
	k := msg.String()
	if (k == "esc" || k == "shift+tab") && !(m.step == stReview && m.reviewPhase == 1) {
		m.back()
		return nil
	}
	switch m.step {
	case stCheck:
		switch k {
		case "r":
			if m.checksDone() {
				return m.startChecks()
			}
		case "enter":
			switch {
			case !m.checksDone():
				m.errMsg = "checks are still running…"
			case m.checksFailed() > 0:
				m.errMsg = "fix the failed checks, then press r to run them again"
			default:
				m.next()
			}
		}
	case stDesktop:
		switch k {
		case "up":
			m.desk = cycle(m.desk, len(desktops), -1)
		case "down", "tab":
			m.desk = cycle(m.desk, len(desktops), 1)
		case "1", "2", "3":
			m.desk = int(k[0]-'1') % len(desktops)
		case "enter":
			m.next()
		}
	case stUser:
		switch k {
		case "up":
			m.userCur = cycle(m.userCur, len(m.sys.Users), -1)
		case "down", "tab":
			m.userCur = cycle(m.userCur, len(m.sys.Users), 1)
		case "enter":
			m.next()
		}
	case stConfigs:
		switch k {
		case "up":
			m.cfgCur = cycle(m.cfgCur, len(cfgModes), -1)
		case "down", "tab":
			m.cfgCur = cycle(m.cfgCur, len(cfgModes), 1)
		case "1", "2", "3":
			m.cfgCur = int(k[0]-'1') % len(cfgModes)
		case "enter":
			m.next()
		}
	case stOptions:
		m.optionsKey(k)
	case stReview:
		return m.reviewKey(msg)
	}
	return nil
}

func (m *model) optionsKey(k string) {
	flip := func() {
		switch m.optRow {
		case 0:
			m.update = !m.update
		case 1:
			if m.sys.Btrfs {
				m.snapshot = !m.snapshot
			}
		case 2:
			m.theme = !m.theme
		case 3:
			m.aur = !m.aur
		}
	}
	switch k {
	case "up":
		m.optRow = cycle(m.optRow, 4, -1)
	case "down", "tab":
		m.optRow = cycle(m.optRow, 4, 1)
	case "left", "right", "h", "l", "space":
		flip()
	case "enter":
		m.next()
	}
}

func (m *model) reviewKey(msg tea.KeyPressMsg) tea.Cmd {
	k := msg.String()
	if m.reviewPhase == 0 {
		switch k {
		case "left", "right", "tab", "h", "l":
			m.confirmYes = !m.confirmYes
		case "y", "Y":
			m.confirmYes = true
		case "n", "N":
			m.confirmYes = false
		case "enter":
			if !m.confirmYes {
				return tea.Quit // nothing has been changed
			}
			m.reviewPhase = 1
			m.erase.val = ""
			m.startReveal()
		}
		return nil
	}
	switch k {
	case "esc":
		m.reviewPhase = 0
		m.startReveal()
	case "enter":
		if m.erase.val == "CONVERT" {
			return m.startConvert()
		}
		m.errMsg = "type CONVERT in capitals to continue"
	default:
		m.erase.key(msg)
		m.errMsg = ""
	}
	return nil
}

// ── Conversion lifecycle ───────────────────────────────────────────────────

func (m *model) startConvert() tea.Cmd {
	ctx, cancel := context.WithCancel(context.Background())
	m.cancel = cancel
	m.events = make(chan installEvent, 64)
	m.log, m.stepLabel = nil, "Starting"
	m.progress, m.failed, m.failMsg, m.cancelling = 0, false, "", false
	m.progBar = newSpring(0)
	m.started = m.now
	m.simulated = m.forceSim || !scriptExists()
	m.scr = scrInstall
	m.startReveal()
	go runConvert(ctx, m.cfg(), m.forceSim, m.events)
	return waitEvent(m.events)
}

func (m *model) onInstall(ev installEvent) tea.Cmd {
	if ev.step != "" {
		m.stepLabel = ev.step
	}
	if ev.line != "" {
		m.log = append(m.log, ev.line)
		if len(m.log) > 500 {
			m.log = m.log[len(m.log)-500:]
		}
		if !ev.setProg {
			n := float64(len(m.log))
			m.progress = 0.95 * (1 - 1/(1+n/40))
		}
	}
	if ev.setProg {
		m.progress = max(0, min(1, ev.prog))
	}
	m.progBar.set(m.progress)
	if ev.done {
		m.finished, m.cancel = m.now, nil
		if ev.err != nil {
			m.failed, m.failMsg = true, ev.err.Error()
		} else {
			m.progBar.set(1)
		}
		m.scr = scrResult
		m.startReveal()
		return nil
	}
	return waitEvent(m.events)
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

// summaryRows is shared by the review and result screens.
func (m *model) summaryRows() [][2]string {
	c := m.cfg()
	return [][2]string{
		{"System", m.sys.Distro},
		{"Desktop", desktops[m.desk].name + " — " + desktops[m.desk].desc},
		{"User", c.User},
		{"Configs", cfgModes[m.cfgCur].name},
		{"Update", yesNo(c.Update)},
		{"Snapshot", map[bool]string{true: "yes (Btrfs)", false: "no"}[c.Snapshot]},
		{"Theme", yesNo(c.Theme)},
		{"AUR helper", yesNo(c.AUR)},
	}
}
