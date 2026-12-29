package main

import (
	"crypto/tls"
	"encoding/base64"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// The key the relay prints is the pin scripts/relay-tls-keys.sh prints for the same certificate.
func TestAppKeyIsTheScriptsPin(t *testing.T) {
	if _, err := exec.LookPath("openssl"); err != nil {
		t.Skip("no openssl")
	}
	for _, how := range []string{
		"openssl ecparam -name prime256v1 -genkey -noout -out k; openssl pkey -in k -pubout -outform DER | tail -c 65 > raw",
		"openssl genrsa -out k 2048; openssl rsa -in k -RSAPublicKey_out -outform DER -out raw",
	} {
		dir := t.TempDir()
		run := exec.Command("sh", "-ec", "{ "+how+"; openssl req -new -x509 -key k -out c -days 2 -subj /CN=relay; } 2>/dev/null; openssl dgst -sha256 -binary raw | base64")
		run.Dir = dir
		out, err := run.Output()
		if err != nil {
			t.Fatal(err)
		}
		cert, err := tls.LoadX509KeyPair(filepath.Join(dir, "c"), filepath.Join(dir, "k"))
		if err != nil {
			t.Fatal(err)
		}
		pin, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(out)))
		if err != nil || len(pin) != 32 {
			t.Fatal(err, string(out))
		}
		if got := appKey(cert); got != base64.RawURLEncoding.EncodeToString(pin) {
			t.Errorf("%s: %s", how, got)
		}
		os.RemoveAll(dir)
	}
	if portSuffix(":7443") != "" || portSuffix("0.0.0.0:8443") != ":8443" || portSuffix("[::]:443") != ":443" {
		t.Error("port")
	}
}
