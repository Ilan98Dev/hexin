package main

import (
	"context"
	"strings"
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
	stKeymap step = iota
	stTimezone
	stLocale
	stDisk
	stLayout
	stLuksPass
	stGpu
	stExtras
	stHost
	stUser
	stPass
	stReview
	stCount
)

var stepNames = [stCount]string{
	"Keyboard layout", "Timezone", "Locale", "Target disk",
	"Disk & Btrfs", "Encryption", "Graphics", "Extras", "Hostname", "Admin user",
	"Password", "Review",
}

const (
	tickActive = 33 * time.Millisecond  // ~30 fps while something moves
	tickIdle   = 100 * time.Millisecond // relaxed: shimmer + caret only
	maxSwap    = 32
	revealSpan = 700 * time.Millisecond
	minWidth   = 60
	minHeight  = 20
)

type tickMsg time.Time

func tickCmd(d time.Duration) tea.Cmd {
	return tea.Tick(d, func(t time.Time) tea.Msg { return tickMsg(t) })
}

type model struct {
	w, h     int
	now      time.Time
	t0       time.Time
	scr      screen
	step     step
	reveal   time.Time // when the current view started revealing
	forceSim bool

	stepBar, swapBar, progBar, passBar, luksBar spring

	keymaps, zones, locales picker
	gpu                     int
	gpuDetected             string
	checks                  []check
	disks                   []disk
	diskSample              bool
	diskCur                 int
	swap                    int
	luks, snaps, aur        bool
	layRow                  int
	host, user              input
	pass, pass2             input
	passFocus               int
	luksPass, luksPass2     input
	luksFocus               int
	erase                   input
	confirmYes              bool
	reviewPhase             int
	errMsg                  string

	// install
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
	disks, sample := detectDisks()
	detectedGPU := detectGPU()
	m := &model{
		w: 80, h: 24, now: now, t0: now, reveal: now, forceSim: forceSim,
		stepBar: newSpring(0), swapBar: newSpring(4.0 / maxSwap),
		progBar: newSpring(0), passBar: newSpring(0), luksBar: newSpring(0),
		keymaps: newPicker(loadKeymaps(), detectKeymap()),
		zones:   newPicker(loadZones(), detectZone()),
		locales: newPicker(loadLocales(), detectLocale()),
		gpu:     gpuIndex(detectedGPU), gpuDetected: detectedGPU,
		checks: preflightChecks(),
		disks:  disks, diskSample: sample,
		swap: 4, snaps: true,
		host: input{val: "hexin", max: 63},
		user: input{val: "hexin", max: 32},
		pass: input{mask: true, max: 128}, pass2: input{mask: true, max: 128},
		luksPass: input{mask: true, max: 128}, luksPass2: input{mask: true, max: 128},
		erase: input{max: 8},
	}
	return m
}

func (m *model) Init() tea.Cmd { return tickCmd(tickActive) }

// ── Animation state ────────────────────────────────────────────────────────

func (m *model) revealing() bool { return m.now.Sub(m.reveal) < revealSpan }

func (m *model) animating() bool {
	return m.stepBar.moving() || m.swapBar.moving() || m.progBar.moving() ||
		m.passBar.moving() || m.luksBar.moving() || m.revealing() || m.scr == scrInstall
}

func (m *model) startReveal() { m.reveal = m.now }

func (m *model) phase() float64 {
	return float64(m.now.Sub(m.t0).Milliseconds()%4200) / 4200.0
}

func (m *model) caret() bool { return (m.now.UnixMilli()/530)%2 == 0 }

// ── Navigation ─────────────────────────────────────────────────────────────

// enabled reports whether a step is part of this run. The LUKS passphrase only
// exists when encryption is on.
func (m *model) enabled(s step) bool { return s != stLuksPass || m.luks }

// simulation reports whether this run will not touch a disk: either --sim was
// passed or the backend is only doing a dry run. The backend itself is always
// available because it is embedded in the binary.
func (m *model) simulation() bool { return m.forceSim || dryRun() }

func (m *model) goStep(s step) {
	m.step = s
	m.errMsg = ""
	m.reviewPhase = 0
	m.confirmYes = false
	m.erase.val = ""
	m.passFocus = 0
	m.luksFocus = 0
	m.stepBar.set(float64(s) / float64(stCount-1))
	m.startReveal()
}

func (m *model) next() {
	for s := m.step + 1; s < stCount; s++ {
		if m.enabled(s) {
			m.goStep(s)
			return
		}
	}
}

func (m *model) back() {
	if m.step == stKeymap {
		m.scr = scrWelcome
		m.startReveal()
		return
	}
	for s := m.step - 1; s >= 0; s-- {
		if m.enabled(s) {
			m.goStep(s)
			return
		}
	}
}

func (m *model) cfg() config {
	d := m.disks[m.diskCur]
	return config{
		Keymap: m.keymaps.selected(), TZ: m.zones.selected(), Locale: m.locales.selected(),
		Disk: d.dev, DiskSerial: d.serial, DiskBytes: d.bytes,
		Host: m.host.val, User: m.user.val, Pass: m.pass.val, LuksPass: m.luksPass.val,
		GPU: gpus[m.gpu].id, SwapGiB: m.swap, LUKS: m.luks, Snapshots: m.snaps, AUR: m.aur,
	}
}

// ── Update ─────────────────────────────────────────────────────────────────

func (m *model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.w, m.h = msg.Width, msg.Height
		return m, nil

	case tickMsg:
		m.now = time.Time(msg)
		m.stepBar.step()
		m.swapBar.step()
		m.progBar.step()
		m.passBar.step()
		m.luksBar.step()
		d := tickIdle
		if m.animating() {
			d = tickActive
		}
		return m, tickCmd(d)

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
				m.goStep(stKeymap)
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

func (m *model) wizardKey(msg tea.KeyPressMsg) tea.Cmd {
	k := msg.String()
	// Review has its own two-phase back behaviour.
	if (k == "esc" || k == "shift+tab") && !(m.step == stReview && m.reviewPhase == 1) {
		m.back()
		return nil
	}
	switch m.step {
	case stKeymap:
		if m.keymaps.key(msg) {
			m.next()
		}
	case stTimezone:
		if m.zones.key(msg) {
			m.next()
		}
	case stLocale:
		if m.locales.key(msg) {
			m.next()
		}
	case stDisk:
		switch k {
		case "up":
			if m.diskCur > 0 {
				m.diskCur--
			}
			m.errMsg = ""
		case "down":
			if m.diskCur < len(m.disks)-1 {
				m.diskCur++
			}
			m.errMsg = ""
		case "enter":
			if !m.simulation() && m.disks[m.diskCur].live {
				m.errMsg = "that is the live installation medium; pick another disk"
				return nil
			}
			if !m.simulation() && m.disks[m.diskCur].mounted {
				m.errMsg = "that disk is in use; unmount it first"
				return nil
			}
			m.errMsg = ""
			m.next()
		}
	case stLayout:
		m.layoutKey(k)
	case stLuksPass:
		m.luksKey(msg)
	case stGpu:
		switch k {
		case "up":
			m.gpu = (m.gpu + len(gpus) - 1) % len(gpus)
		case "down", "tab":
			m.gpu = (m.gpu + 1) % len(gpus)
		case "1", "2", "3", "4", "5":
			m.gpu = int(k[0]-'1') % len(gpus)
		case "enter":
			m.next()
		}
	case stExtras:
		switch k {
		case "left", "right", "space", "h", "l", "tab":
			m.aur = !m.aur
		case "enter":
			m.next()
		}
	case stHost:
		m.textStep(msg, &m.host, validHost)
	case stUser:
		m.textStep(msg, &m.user, validUser)
	case stPass:
		m.passKey(msg)
	case stReview:
		return m.reviewKey(msg)
	}
	return nil
}

func (m *model) layoutKey(k string) {
	adj := func(d int) {
		m.swap += d
		if m.swap < 0 {
			m.swap = 0
		}
		if m.swap > maxSwap {
			m.swap = maxSwap
		}
		m.swapBar.set(float64(m.swap) / maxSwap)
	}
	switch k {
	case "up":
		m.layRow = (m.layRow + 2) % 3
	case "down", "tab":
		m.layRow = (m.layRow + 1) % 3
	case "left", "h":
		switch m.layRow {
		case 0:
			adj(-1)
		case 1:
			m.luks = !m.luks
		case 2:
			m.snaps = !m.snaps
		}
	case "right", "l":
		switch m.layRow {
		case 0:
			adj(1)
		case 1:
			m.luks = !m.luks
		case 2:
			m.snaps = !m.snaps
		}
	case "pgup":
		if m.layRow == 0 {
			adj(-4)
		}
	case "pgdown":
		if m.layRow == 0 {
			adj(4)
		}
	case "space":
		switch m.layRow {
		case 1:
			m.luks = !m.luks
		case 2:
			m.snaps = !m.snaps
		}
	case "enter":
		m.next()
	}
}

func (m *model) textStep(msg tea.KeyPressMsg, in *input, valid func(string) string) {
	if msg.String() == "enter" {
		if e := valid(in.val); e != "" {
			m.errMsg = e
			return
		}
		m.next()
		return
	}
	in.key(msg)
	m.errMsg = ""
}

func (m *model) passKey(msg tea.KeyPressMsg) {
	cur := &m.pass
	if m.passFocus == 1 {
		cur = &m.pass2
	}
	switch msg.String() {
	case "up":
		m.passFocus = 0
	case "down", "tab":
		m.passFocus = 1
	case "enter":
		if e := validPass(m.pass.val); e != "" {
			m.errMsg, m.passFocus = e, 0
			return
		}
		if m.passFocus == 0 {
			m.passFocus, m.errMsg = 1, ""
			return
		}
		if m.pass.val != m.pass2.val {
			m.errMsg = "passwords do not match"
			return
		}
		m.next()
	default:
		cur.key(msg)
		m.errMsg = ""
		m.passBar.set(float64(passScore(m.pass.val)) / 4)
	}
}

func (m *model) luksKey(msg tea.KeyPressMsg) {
	cur := &m.luksPass
	if m.luksFocus == 1 {
		cur = &m.luksPass2
	}
	switch msg.String() {
	case "up":
		m.luksFocus = 0
	case "down", "tab":
		m.luksFocus = 1
	case "enter":
		if e := validPass(m.luksPass.val); e != "" {
			m.errMsg, m.luksFocus = e, 0
			return
		}
		if m.luksFocus == 0 {
			m.luksFocus, m.errMsg = 1, ""
			return
		}
		if m.luksPass.val != m.luksPass2.val {
			m.errMsg = "passphrases do not match"
			return
		}
		m.next()
	default:
		cur.key(msg)
		m.errMsg = ""
		m.luksBar.set(float64(passScore(m.luksPass.val)) / 4)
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
				m.back() // nothing has been written; return to the wizard
				return nil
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
		if m.erase.val == "ERASE" {
			return m.startInstall()
		}
		m.errMsg = "type ERASE in capitals to continue"
	default:
		m.erase.key(msg)
		m.errMsg = ""
	}
	return nil
}

// ── Install lifecycle ──────────────────────────────────────────────────────

func (m *model) startInstall() tea.Cmd {
	ctx, cancel := context.WithCancel(context.Background())
	m.cancel = cancel
	m.events = make(chan installEvent, 64)
	m.log = nil
	m.stepLabel = "Starting"
	m.progress, m.failed, m.failMsg, m.cancelling = 0, false, "", false
	m.progBar = newSpring(0)
	m.started = m.now
	m.simulated = m.simulation()
	m.scr = scrInstall
	m.startReveal()
	go runInstall(ctx, m.cfg(), m.forceSim, m.events)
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
		if !ev.setProg { // no explicit progress: creep towards 95%
			n := float64(len(m.log))
			m.progress = 0.95 * (1 - 1/(1+n/40))
		}
	}
	if ev.setProg {
		if ev.prog < 0 {
			ev.prog = 0
		}
		if ev.prog > 1 {
			ev.prog = 1
		}
		m.progress = ev.prog
	}
	m.progBar.set(m.progress)
	if ev.done {
		m.finished = m.now
		m.cancel = nil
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

// summaryRows is shared by the review and result screens.
func (m *model) summaryRows() [][2]string {
	c := m.cfg()
	swap := "no swap"
	if c.SwapGiB > 0 {
		swap = strings.TrimSpace(itoa(c.SwapGiB)) + " GiB swapfile"
	}
	aur := "AUR off"
	if c.AUR {
		aur = "AUR on"
	}
	return [][2]string{
		{"Keyboard", c.Keymap},
		{"Locale", c.Locale},
		{"Timezone", c.TZ},
		{"Disk", m.disks[m.diskCur].label()},
		{"Layout", "Btrfs (@ @home @log @pkg" + map[bool]string{true: " @snapshots", false: ""}[c.Snapshots] + "), " + swap + ", " + aur},
		{"Encryption", map[bool]string{true: "LUKS2", false: "off"}[c.LUKS]},
		{"Graphics", gpus[m.gpu].name},
		{"Hostname", c.Host},
		{"User", c.User},
		{"Password", strings.Repeat("●", min(len([]rune(c.Pass)), 12)) + " (" + itoa(len([]rune(c.Pass))) + " chars)"},
	}
}
