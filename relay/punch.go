package main

// UDP meeting point for direct connections (hole punching). Both devices send
//
//	"KP1 <punch id> <h|p> [local ip:port,...]"
//
// from the UDP port they will stream on. The relay answers each with "PEER <ip:port> [local,...]" of the
// other side once both have checked in (the local addresses let two devices behind the same router meet
// on the LAN, since many routers can't loop traffic back to their own public address), so each can send straight to the other's public address and open its own
// NAT. The punch id is derived from the session keys; the relay learns nothing but two addresses.

import (
	"log"
	"net"
	"strings"
	"sync"
	"time"
)

type punchEntry struct {
	addr   [2]*net.UDPAddr // 0 = host (Mac), 1 = phone
	local  [2]string
	seen   time.Time
	source string // who made the entry, for the per-source limit
}

type puncher struct {
	mu        sync.Mutex
	entries   map[string]*punchEntry
	perSource map[string]int
	in, out   *rateTable
	// connected reports whether a source has a TCP connection open here. A forged address has none, so
	// a flood of those can only fill half of the table.
	connected func(source string) bool
	now       func() time.Time
}

func newPuncher(connected func(string) bool) *puncher {
	return &puncher{entries: map[string]*punchEntry{}, perSource: map[string]int{}, connected: connected, now: time.Now,
		in:  newRateTable(maxPunchSources, 2*punchInPerSecond, punchInPerSecond, time.Second),
		out: newRateTable(maxPunchSources, 2*punchOutPerSecond, punchOutPerSecond, time.Second)}
}

func (p *puncher) sweep() {
	p.mu.Lock()
	for id, e := range p.entries {
		if p.now().Sub(e.seen) > time.Minute {
			delete(p.entries, id)
			if p.perSource[e.source]--; p.perSource[e.source] <= 0 {
				delete(p.perSource, e.source)
			}
		}
	}
	p.mu.Unlock()
	p.in.sweep(p.now())
	p.out.sweep(p.now())
}

func servePunch(addr string, connected func(string) bool) {
	pc, err := net.ListenPacket("udp", addr)
	if err != nil {
		log.Fatal(err)
	}
	conn := pc.(*net.UDPConn)
	p := newPuncher(connected)
	go func() {
		for range time.Tick(30 * time.Second) {
			p.sweep()
		}
	}()
	log.Printf("punch meeting point on udp %s", addr)
	buf := make([]byte, 512)
	for {
		n, from, err := conn.ReadFromUDP(buf)
		if err != nil {
			continue
		}
		p.handle(string(buf[:n]), from, func(text string, to *net.UDPAddr) { conn.WriteToUDP([]byte(text), to) })
	}
}

// handle takes one packet and sends what it leads to.
func (p *puncher) handle(packet string, from *net.UDPAddr, send func(string, *net.UDPAddr)) {
	fields := strings.Fields(packet)
	if (len(fields) != 3 && len(fields) != 4) || fields[0] != "KP1" || len(fields[1]) != 32 || (fields[2] != "h" && fields[2] != "p") {
		return
	}
	source := sourceKey(from.IP.String())
	if !p.in.take(source, p.now()) {
		return
	}
	role := 0
	if fields[2] == "p" {
		role = 1
	}
	p.mu.Lock()
	e := p.entries[fields[1]]
	if e == nil {
		if len(p.entries) >= maxPunches || p.perSource[source] >= maxPunchesPerSource ||
			len(p.entries) >= maxUnknownPunches && !p.connected(source) {
			p.mu.Unlock()
			return
		}
		e = &punchEntry{source: source}
		p.entries[fields[1]] = e
		p.perSource[source]++
	}
	e.addr[role] = from
	if len(fields) == 4 && len(fields[3]) <= 200 {
		e.local[role] = fields[3]
	}
	e.seen = p.now()
	other := e.addr[1-role]
	otherLocal, myLocal := e.local[1-role], e.local[role]
	p.mu.Unlock()
	if other == nil {
		return
	}
	// Tell both, so neither waits for its next retry. Local addresses only go to a device that
	// sent its own (older apps read "PEER <ip:port>" and nothing more).
	toMe, toOther := "PEER "+other.String(), "PEER "+from.String()
	if myLocal != "" && otherLocal != "" {
		toMe += " " + otherLocal
		toOther += " " + myLocal
	}
	// Either address may be forged: whoever is behind it gets no more than punchOutPerSecond.
	for _, m := range []struct {
		text string
		to   *net.UDPAddr
	}{{toMe, from}, {toOther, other}} {
		if p.out.take(sourceKey(m.to.IP.String()), p.now()) {
			send(m.text, m.to)
		}
	}
}

const maxPunchSources = 50000
