package main

// Limits against floods. They are chosen so that nobody has to change anything: a relay under no attack
// never reaches them, and apps already installed see at most a closed connection, which they retry.

import (
	"net"
	"sync"
	"time"
)

const (
	// Macs that keep a control link here. They may never take every connection (maxConns): phones, and
	// the Macs' answers to them, need the rest.
	maxNewHosts       = 2500 // from here on only Macs seen in the last day get in …
	maxHosts          = 3000 // … and from here on nobody new to the list
	maxHostsPerSource = 24   // of the maxConnsPerIP connections one source may hold
	newHostBurst      = 30   // Mac ids not seen in the last day, per source at once …
	newHostsPerHour   = 60   // … and per hour after that
	seenFor           = 24 * time.Hour
	maxSeen           = 50_000
	maxNewHostSources = 20_000 // sources whose new Macs are counted

	// The UDP meeting point. A sender's address can be forged there, so:
	maxPunches          = 10_000
	maxUnknownPunches   = maxPunches / 2 // above this, only for sources with a connection open here
	maxPunchesPerSource = 64
	punchInPerSecond    = 20 // packets taken from one source, burst twice that
	punchOutPerSecond   = 60 // packets sent to one address, burst twice that, whoever asked for them
)

// hostLimits decides which Macs may register. Call its methods with relay.mu held.
type hostLimits struct {
	perSource map[string]int
	seen      map[string]time.Time // host id → when it was last here
	fresh     *rateTable
	now       func() time.Time
	max       int // maxNewHosts, maxHosts; smaller in tests
	maxKnown  int
}

func newHostLimits() *hostLimits {
	return &hostLimits{perSource: map[string]int{}, seen: map[string]time.Time{},
		fresh: newRateTable(maxNewHostSources, newHostBurst, newHostsPerHour, time.Hour), now: time.Now,
		max: maxNewHosts, maxKnown: maxHosts}
}

// admit counts a Mac that has proven its id; done must be called once it is gone. online is how many
// other Macs are here. A refusal is a short reason, fit for the answer line.
func (l *hostLimits) admit(id, source string, online int) (why string) {
	now := l.now()
	at, known := l.seen[id]
	known = known && now.Sub(at) < seenFor
	switch {
	case l.perSource[source] >= maxHostsPerSource:
		return "too many Macs from this address"
	case online >= l.maxKnown, online >= l.max && !known:
		return "the relay is full"
	case !known && !l.fresh.take(source, now):
		return "too many new Macs from this address"
	}
	if !known && len(l.seen) >= maxSeen {
		l.sweep()
	}
	if known || len(l.seen) < maxSeen {
		l.seen[id] = now
	}
	l.perSource[source]++
	return ""
}

func (l *hostLimits) done(id, source string) {
	if _, ok := l.seen[id]; ok {
		l.seen[id] = l.now()
	}
	if l.perSource[source]--; l.perSource[source] <= 0 {
		delete(l.perSource, source)
	}
}

func (l *hostLimits) sweep() {
	now := l.now()
	for id, at := range l.seen {
		if now.Sub(at) >= seenFor {
			delete(l.seen, id)
		}
	}
	l.fresh.sweep(now)
}

// sourceOf is the limits' name for the other end of a connection.
func sourceOf(c net.Conn) string {
	addr, _, _ := net.SplitHostPort(c.RemoteAddr().String())
	return sourceKey(addr)
}

// rateTable is a bounded set of token buckets.
type rateTable struct {
	mu        sync.Mutex
	m         map[string]*rateBucket
	max       int
	burst     float64
	perSecond float64
	lastSweep time.Time
}

type rateBucket struct {
	tokens float64
	last   time.Time
}

func newRateTable(max int, burst float64, per float64, window time.Duration) *rateTable {
	return &rateTable{m: map[string]*rateBucket{}, max: max, burst: burst, perSecond: per / window.Seconds()}
}

// take spends one token of key's bucket.
func (t *rateTable) take(key string, now time.Time) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	b := t.m[key]
	if b == nil {
		if len(t.m) >= t.max {
			// Full: make room once a second at most, so a flood of new keys cannot keep the table busy.
			if now.Sub(t.lastSweep) >= time.Second {
				t.sweepLocked(now)
			}
			if len(t.m) >= t.max {
				return false
			}
		}
		b = &rateBucket{tokens: t.burst, last: now}
		t.m[key] = b
	}
	b.tokens = min(t.burst, b.tokens+now.Sub(b.last).Seconds()*t.perSecond)
	b.last = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

// sweep forgets every bucket that has refilled: it says nothing a new bucket would not.
func (t *rateTable) sweep(now time.Time) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.sweepLocked(now)
}

func (t *rateTable) sweepLocked(now time.Time) {
	t.lastSweep = now
	for k, b := range t.m {
		if b.tokens+now.Sub(b.last).Seconds()*t.perSecond >= t.burst {
			delete(t.m, k)
		}
	}
}

func (t *rateTable) size() int {
	t.mu.Lock()
	defer t.mu.Unlock()
	return len(t.m)
}
