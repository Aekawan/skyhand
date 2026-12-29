package main

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"log"
	"net"
	"os"
	"strings"
	"testing"
	"time"
)

type testMac struct {
	c   net.Conn
	r   *bufio.Reader
	end chan struct{} // closed when the relay has let go of it
}

// register connects a Mac from ip and returns the relay's answer to its signature.
func register(t *testing.T, s *relay, key ed25519.PrivateKey, ip string) (*testMac, string) {
	t.Helper()
	a, b := net.Pipe()
	m := &testMac{c: a, r: bufio.NewReader(a), end: make(chan struct{})}
	go func() { s.handle(fromAddr{b, ip}); close(m.end) }()
	a.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintf(a, "HOST %s\n", base64.RawURLEncoding.EncodeToString(key.Public().(ed25519.PublicKey)))
	line, err := m.r.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	challenge := strings.TrimSpace(strings.TrimPrefix(line, "CHALLENGE "))
	fmt.Fprintf(a, "%s\n", base64.RawURLEncoding.EncodeToString(ed25519.Sign(key, []byte("kite-relay:"+challenge))))
	line, err = m.r.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return m, strings.TrimSpace(line)
}

func (m *testMac) leave() { m.c.Close(); <-m.end }

func newKey() ed25519.PrivateKey { _, k, _ := ed25519.GenerateKey(rand.Reader); return k }

func TestMacsPerSource(t *testing.T) {
	s := newRelay()
	var macs []*testMac
	for i := 0; i < maxHostsPerSource; i++ {
		m, answer := register(t, s, newKey(), "203.0.113.7")
		if answer != "OK" {
			t.Fatalf("Mac %d: %s", i, answer)
		}
		macs = append(macs, m)
	}
	m, answer := register(t, s, newKey(), "203.0.113.7")
	if !strings.HasPrefix(answer, "ERR too many Macs") {
		t.Fatalf("one too many: %q", answer)
	}
	<-m.end
	if _, answer := register(t, s, newKey(), "203.0.113.8"); answer != "OK" {
		t.Fatalf("another source: %q", answer)
	}
	macs[0].leave()
	if _, answer := register(t, s, newKey(), "203.0.113.7"); answer != "OK" {
		t.Fatalf("after one left: %q", answer)
	}
}

func TestNewMacIDsAreRateLimitedButKnownOnesReturn(t *testing.T) {
	s := newRelay()
	now := time.Now()
	s.limits.now = func() time.Time { return now }
	mine := newKey()
	m, _ := register(t, s, mine, "203.0.113.7")
	m.leave()
	for i := 1; i < newHostBurst; i++ {
		m, answer := register(t, s, newKey(), "203.0.113.7")
		if answer != "OK" {
			t.Fatalf("id %d: %q", i, answer)
		}
		m.leave()
	}
	if _, answer := register(t, s, newKey(), "203.0.113.7"); !strings.HasPrefix(answer, "ERR too many new Macs") {
		t.Fatalf("a flood of ids: %q", answer)
	}
	for i := 0; i < 100; i++ { // a Mac on a bad link keeps coming back
		m, answer := register(t, s, mine, "203.0.113.7")
		if answer != "OK" {
			t.Fatalf("known Mac, time %d: %q", i, answer)
		}
		m.leave()
	}
	now = now.Add(time.Hour)
	if _, answer := register(t, s, newKey(), "203.0.113.7"); answer != "OK" {
		t.Fatalf("an hour later: %q", answer)
	}
}

func TestFullRelayKeepsRoomForKnownMacs(t *testing.T) {
	s := newRelay()
	s.limits.max, s.limits.maxKnown = 2, 3
	known := newKey()
	m, _ := register(t, s, known, "203.0.113.1")
	m.leave()
	register(t, s, newKey(), "203.0.113.2")
	register(t, s, newKey(), "203.0.113.3")
	if _, answer := register(t, s, newKey(), "203.0.113.4"); answer != "ERR the relay is full" {
		t.Fatalf("a new Mac: %q", answer)
	}
	if _, answer := register(t, s, known, "203.0.113.1"); answer != "OK" {
		t.Fatalf("a known Mac: %q", answer)
	}
	if _, answer := register(t, s, known, "203.0.113.1"); answer != "OK" { // replaces its own old link
		t.Fatalf("the same Mac again: %q", answer)
	}
}

func TestLogHasNoAddress(t *testing.T) {
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	m, answer := register(t, newRelay(), newKey(), "203.0.113.7")
	m.leave()
	if answer != "OK" || !strings.Contains(out.String(), "online") {
		t.Fatalf("answer %q, log %q", answer, out.String())
	}
	if strings.Contains(out.String(), "203.0.113") || strings.Contains(out.String(), "50000") {
		t.Fatalf("the log has the Mac's address: %q", out.String())
	}
}

func punchFrom(p *puncher, ip string, id int, role string) (sent []string) {
	p.handle(fmt.Sprintf("KP1 %032x %s", id, role), &net.UDPAddr{IP: net.ParseIP(ip), Port: 4000},
		func(text string, to *net.UDPAddr) { sent = append(sent, to.String()+" "+text) })
	return
}

func TestPunchStillIntroducesBothSides(t *testing.T) {
	p := newPuncher(func(string) bool { return false })
	if got := punchFrom(p, "203.0.113.1", 1, "h"); got != nil {
		t.Fatalf("one side alone: %v", got)
	}
	got := punchFrom(p, "203.0.113.2", 1, "p")
	if len(got) != 2 || got[0] != "203.0.113.2:4000 PEER 203.0.113.1:4000" || got[1] != "203.0.113.1:4000 PEER 203.0.113.2:4000" {
		t.Fatalf("got %v", got)
	}
}

func TestPunchTableKeepsRoomForConnectedDevices(t *testing.T) {
	now := time.Now()
	p := newPuncher(func(source string) bool { return source == "203.0.113.9" })
	p.now = func() time.Time { return now }
	for i := 0; i < maxPunchesPerSource+10; i++ {
		now = now.Add(100 * time.Millisecond)
		punchFrom(p, "198.51.100.1", i, "h")
	}
	if len(p.entries) != maxPunchesPerSource {
		t.Fatalf("one source made %d entries", len(p.entries))
	}
	for i := 0; i < maxPunches; i++ { // a flood from forged addresses
		punchFrom(p, fmt.Sprintf("10.%d.%d.%d", i>>16, i>>8&255, i&255), 1000+i, "h")
	}
	if len(p.entries) != maxUnknownPunches {
		t.Fatalf("strangers filled %d places", len(p.entries))
	}
	punchFrom(p, "203.0.113.9", 999_999, "h")
	if got := punchFrom(p, "203.0.113.10", 999_999, "p"); len(got) != 2 {
		t.Fatalf("a connected Mac and its phone: %v", got)
	}
	now = now.Add(2 * time.Minute)
	p.sweep()
	if len(p.entries) != 0 || len(p.perSource) != 0 {
		t.Fatalf("left over: %d entries, %d sources", len(p.entries), len(p.perSource))
	}
}

func TestPunchCannotFloodSomeoneElse(t *testing.T) {
	now := time.Now()
	p := newPuncher(func(string) bool { return false })
	p.now = func() time.Time { return now }
	hits := 0
	for i := 0; i < 5000; i++ { // every packet from another address, all naming the same victim as their peer
		if i%50 == 0 {
			punchFrom(p, "203.0.113.66", i/50, "h")
		}
		for _, m := range punchFrom(p, fmt.Sprintf("10.1.%d.%d", i>>8, i&255), i/50, "p") {
			if strings.HasPrefix(m, "203.0.113.66:") {
				hits++
			}
		}
	}
	if hits > 2*punchOutPerSecond {
		t.Fatalf("%d packets sent to the victim at once", hits)
	}
}
