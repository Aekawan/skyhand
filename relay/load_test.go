package main

import (
	"bufio"
	"crypto/ed25519"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func TestLoadPerSource(t *testing.T) {
	s := newRelay()
	s.mu.Lock()
	defer s.mu.Unlock()
	for range maxWaitingPerSource {
		if !s.wait("mac", "a") {
			t.Fatal("refused below the limit")
		}
	}
	if s.wait("mac", "a") {
		t.Error("one source may wait without end")
	}
	if !s.wait("mac", "b") || !s.wait("another Mac", "a") {
		t.Error("one source keeps others out")
	}
	// Running sessions take none of the places for those who wait.
	for range maxWaitingPerSource {
		if !s.run("mac", "a") {
			t.Fatal("a waiting phone could not start")
		}
	}
	for range maxRunningPerSource - maxWaitingPerSource {
		if !s.wait("mac", "a") || !s.run("mac", "a") {
			t.Fatal("refused below the limit of running sessions")
		}
	}
	if s.wait("mac", "a") {
		t.Error("one source may run sessions without end")
	}
	if !s.wait("mac", "c") || !s.run("mac", "c") {
		t.Error("one source's sessions keep another out")
	}
	// All of them end: nothing is left behind.
	for range maxRunningPerSource {
		s.leave("mac", "a")
	}
	s.leave("mac", "c")
	s.giveUp("mac", "b")
	s.giveUp("another Mac", "a")
	if len(s.perHost) != 0 {
		t.Errorf("left behind: %v", s.perHost)
	}
}

func TestLoadPerMac(t *testing.T) {
	s := newRelay()
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for i := range 100 {
		if s.wait("mac", fmt.Sprint("waiting", i)) {
			n++
		}
	}
	if n != maxWaiting {
		t.Errorf("%d phones wait for one Mac, want %d", n, maxWaiting)
	}
	// Two that started waiting before the last place was taken: one of them gets it.
	s = newRelay()
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := range maxRunning - 1 {
		src := fmt.Sprint("running", i)
		if !s.wait("mac", src) || !s.run("mac", src) {
			t.Fatal("refused below the limit")
		}
	}
	if !s.wait("mac", "a") || !s.wait("mac", "b") || !s.run("mac", "a") {
		t.Fatal("refused below the limit")
	}
	if s.run("mac", "b") {
		t.Error("more sessions than a Mac may have")
	}
	if _, there := s.perHost["mac"].from["b"]; there || s.perHost["mac"].waiting != 0 {
		t.Error("the refused one left something behind")
	}
}

// dial connects a phone from ip and sends what an app sends first.
func dial(s *relay, id, ip string) net.Conn {
	a, b := net.Pipe()
	go s.handle(fromAddr{b, ip})
	a.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintf(a, "DIAL %s\n", id)
	return a
}

func TestDialThroughTheLimits(t *testing.T) {
	s := newRelay()
	key := newKey()
	mac, answer := register(t, s, key, "10.0.0.1")
	if !strings.HasPrefix(answer, "OK") {
		t.Fatal(answer)
	}
	defer mac.leave()
	id := hostID(key.Public().(ed25519.PublicKey))
	sessionID := func() string {
		line, err := mac.r.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		return strings.TrimSpace(strings.TrimPrefix(line, "CONNECT "))
	}
	// Somebody dials from one place until no more is let through …
	var strangers []net.Conn
	for range maxWaitingPerSource {
		strangers = append(strangers, dial(s, id, "203.0.113.7"))
		sessionID()
	}
	extra := dial(s, id, "203.0.113.7")
	if _, err := extra.Read(make([]byte, 1)); err != io.EOF {
		t.Errorf("one dial too many: %v, want a closed connection", err)
	}
	// … and the owner, elsewhere, still gets a session that carries both ways.
	phone := dial(s, id, "198.51.100.9")
	sid := sessionID()
	a, b := net.Pipe()
	go s.handle(fromAddr{b, "10.0.0.1"})
	a.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintf(a, "ACCEPT %s\nhello from the Mac\n", sid)
	if line, err := bufio.NewReader(phone).ReadString('\n'); err != nil || line != "hello from the Mac\n" {
		t.Fatalf("got %q, %v", line, err)
	}
	fmt.Fprint(phone, "hello from the phone\n")
	if line, err := bufio.NewReader(a).ReadString('\n'); err != nil || line != "hello from the phone\n" {
		t.Fatalf("got %q, %v", line, err)
	}
	s.mu.Lock()
	if m := s.perHost[id]; m.running != 1 || m.waiting != maxWaitingPerSource || len(s.pending) != maxWaitingPerSource {
		t.Errorf("running %d, waiting %d, pending %d", m.running, m.waiting, len(s.pending))
	}
	s.mu.Unlock()
	phone.Close()
	a.Close()
	for _, c := range strangers {
		c.Close()
	}
}

func TestReadDialP(t *testing.T) {
	id := strings.Repeat("ab", 16)
	jws := "h.p.s"
	r := bufio.NewReader(strings.NewReader(jws + "REST"))
	gotID, gotJWS, err := readDialP(r, id+" 5")
	if err != nil || gotID != id || string(gotJWS) != jws {
		t.Fatalf("got %q %q %v", gotID, gotJWS, err)
	}
	if rest, _ := io.ReadAll(r); string(rest) != "REST" {
		t.Fatalf("bytes after the JWS were consumed: %q", rest)
	}
	big := strings.Repeat("x", 16385)
	for _, arg := range []string{id + " 16385", id + " 0", id + " -1", id + " +5", id + " 05", id + " x", id, "short 5", id + " 5 extra"} {
		if _, _, err := readDialP(bufio.NewReader(strings.NewReader(big)), arg); err == nil {
			t.Errorf("readDialP(%q) accepted", arg)
		}
	}
	if _, j, err := readDialP(bufio.NewReader(strings.NewReader(big)), id+" 16384"); err != nil || len(j) != 16384 {
		t.Errorf("max size: %v", err)
	}
	if _, _, err := readDialP(bufio.NewReader(strings.NewReader("abc")), id+" 5"); err == nil {
		t.Error("short body accepted")
	}
}

type fromAddr struct {
	net.Conn
	ip string
}

func (f fromAddr) RemoteAddr() net.Addr { return &net.TCPAddr{IP: net.ParseIP(f.ip), Port: 50000} }
