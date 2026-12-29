package main

import (
	"bytes"
	"crypto/ed25519"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"strings"
	"testing"
	"time"
)

func ask(s *relay, request string) string {
	a, b := net.Pipe()
	go s.handle(fromAddr{b, "203.0.113.7"})
	a.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprint(a, request)
	answer, _ := io.ReadAll(a)
	return string(answer)
}

func TestRequestsOfTheHostedRelay(t *testing.T) {
	id := strings.Repeat("ab", 16)
	if got := ask(newRelay(), "LEFT "+id+"\n"); got != "LEFT -1\n" {
		t.Errorf("LEFT: %q", got)
	}
	if got := ask(newRelay(), "PUSH 5\nhello"); got != "ERR 503 relay: push is not set up on this relay\n" {
		t.Errorf("PUSH: %q", got)
	}
	if got := ask(newRelay(), "PUSH 99999999\n"); got != "" {
		t.Errorf("a push of any size: %q", got)
	}
}

// A phone that sends a pass is let through like any other, and the pass stays out of the log.
func TestPassIsNotNeededAndNotLogged(t *testing.T) {
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	s := newRelay()
	key := newKey()
	mac, _ := register(t, s, key, "10.0.0.1")
	a, b := net.Pipe()
	go s.handle(fromAddr{b, "203.0.113.7"})
	a.SetDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprintf(a, "DIALP %s 6\nSECRET", hostID(key.Public().(ed25519.PublicKey)))
	line, err := mac.r.ReadString('\n')
	if err != nil || !strings.HasPrefix(line, "CONNECT ") {
		t.Fatalf("got %q, %v", line, err)
	}
	a.Close()
	mac.leave()
	if strings.Contains(out.String(), "SECRET") {
		t.Error("the pass is in the log")
	}
}
