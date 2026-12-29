package main

// How many phones may dial one Mac. Whoever knows a Mac's relay id can dial it (they get no further than the
// Mac's own handshake), so dialling must not keep the Mac's owner out: phones that wait for the Mac and sessions
// that run are counted apart, and one source gets only a part of either.

const (
	maxWaiting          = 16 // phones waiting for one Mac to answer …
	maxWaitingPerSource = 4  // … of them from one source
	maxRunning          = 32 // sessions of one Mac …
	maxRunningPerSource = 8  // … of them from one source (an iPhone and an iPad at the same place need up to six)
)

type load struct{ waiting, running int }

// macLoad is what is going on for one Mac; use it with relay.mu held.
type macLoad struct {
	load
	from map[string]*load // source → its part
}

// wait takes a place for a phone that waits for the Mac; false when there is none.
func (s *relay) wait(id, source string) bool {
	m := s.perHost[id]
	if m == nil {
		m = &macLoad{from: map[string]*load{}}
		s.perHost[id] = m
	}
	f := m.from[source]
	if f == nil {
		f = &load{}
	}
	if m.waiting >= maxWaiting || f.waiting >= maxWaitingPerSource || m.running >= maxRunning || f.running >= maxRunningPerSource {
		s.tidy(id, source)
		return false
	}
	m.from[source] = f
	m.waiting++
	f.waiting++
	return true
}

// run turns a waiting phone into a running session; false when the Mac or the source has enough of them by now.
// The place is given back either way: call leave only after true.
func (s *relay) run(id, source string) bool {
	m := s.perHost[id]
	f := m.from[source]
	m.waiting--
	f.waiting--
	if m.running >= maxRunning || f.running >= maxRunningPerSource {
		s.tidy(id, source)
		return false
	}
	m.running++
	f.running++
	return true
}

// giveUp ends a wait that led to no session.
func (s *relay) giveUp(id, source string) {
	m := s.perHost[id]
	m.waiting--
	m.from[source].waiting--
	s.tidy(id, source)
}

// leave ends a running session.
func (s *relay) leave(id, source string) {
	m := s.perHost[id]
	m.running--
	m.from[source].running--
	s.tidy(id, source)
}

func (s *relay) tidy(id, source string) {
	m := s.perHost[id]
	if m == nil {
		return
	}
	if f := m.from[source]; f != nil && *f == (load{}) {
		delete(m.from, source)
	}
	if m.load == (load{}) {
		delete(s.perHost, id)
	}
}
