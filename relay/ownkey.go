package main

import (
	"crypto/ecdsa"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"net"
)

// appKey is what the apps pin for a relay with a key of its own: the SHA-256 of the raw public key (RelayTLS.swift),
// written after the "#" in the relay's address. Empty for a kind of key the apps cannot check that way.
func appKey(cert tls.Certificate) string {
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	if err != nil {
		return ""
	}
	var raw []byte
	switch k := leaf.PublicKey.(type) {
	case *ecdsa.PublicKey:
		p, err := k.ECDH()
		if err != nil {
			return ""
		}
		raw = p.Bytes()
	case *rsa.PublicKey:
		raw = x509.MarshalPKCS1PublicKey(k)
	default:
		return ""
	}
	sum := sha256.Sum256(raw)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

// portSuffix is ":port" when the apps would not guess it.
func portSuffix(listen string) string {
	_, port, err := net.SplitHostPort(listen)
	if err != nil || port == "7443" {
		return ""
	}
	return ":" + port
}
