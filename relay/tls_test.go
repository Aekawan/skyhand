package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"math/big"
	"net"
	"strings"
	"testing"
	"time"
)

func testTLSConfig(t *testing.T) *tls.Config {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	tmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "relay"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}, MinVersion: tls.VersionTLS13}
}

// Both plain and TLS clients reach the same handler on the same listener.
func TestTLSAndPlainOnOnePort(t *testing.T) {
	s := newRelay()
	s.tls = testTLSConfig(t)
	pub, _, _ := ed25519.GenerateKey(rand.Reader)
	hello := "HOST " + base64.RawURLEncoding.EncodeToString(pub) + "\n"
	for _, useTLS := range []bool{false, true} {
		a, b := net.Pipe()
		go s.handle(b)
		var c net.Conn = a
		if useTLS {
			tc := tls.Client(a, &tls.Config{InsecureSkipVerify: true, MinVersion: tls.VersionTLS13})
			if err := tc.Handshake(); err != nil {
				t.Fatalf("handshake: %v", err)
			}
			c = tc
		}
		c.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := c.Write([]byte(hello)); err != nil {
			t.Fatal(err)
		}
		line, err := bufio.NewReader(c).ReadString('\n')
		if err != nil || !strings.HasPrefix(line, "CHALLENGE ") {
			t.Fatalf("tls=%v: got %q, %v", useTLS, line, err)
		}
		c.Close()
	}
	if s.tlsSessions.Load() != 1 {
		t.Fatalf("tls sessions %d", s.tlsSessions.Load())
	}
}
