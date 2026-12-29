// skyhand-relay (formerly kite-relay): the meeting point for Skyhand when the iPhone and the Mac can't reach each other directly
// (different networks, no Tailscale). It only pipes bytes between the two: every frame after the
// handshake is already end-to-end encrypted with keys the relay never sees, and the handshake itself is
// authenticated with the keys saved at pairing, so the relay can't read or impersonate either side.
//
// Wire format (one text line per step, then raw bytes):
//
//	Mac control:  -> "HOST <ed25519 pubkey, base64url>"   <- "CHALLENGE <hex>"
//	              -> "<signature of 'kite-relay:'+challenge, base64url>"   <- "OK"
//	                 (the "kite-relay:" prefix predates the rename and stays: existing Macs sign it)
//	                 or "ERR <why>" and the end of the connection, when a limit is reached (limits.go)
//	              <- "CONNECT <session id>"   (one per phone that dials; "PING" every 25 s)
//	Phone:        -> "DIAL <host id>"   then the normal Skyhand protocol, piped once the Mac accepts
//	          or  -> "DIALP <host id> <n>" + exactly n bytes of a pass (n <= 16384), then the same
//	Phone:        -> "LEFT <host id>"   <- "LEFT <seconds>"   (relay time left today for that Mac;
//	                 -1: this relay has no such limit)
//	Mac data:     -> "ACCEPT <session id>"   then the normal Skyhand protocol
//	Mac push:     -> "PUSH <n>" + exactly n bytes of JSON   <- "OK" or "ERR <status> <reason>"
//
// What a relay does with a pass, a time limit and a push is in service.go.
//
// host id = hex of the first 16 bytes of SHA-256(Mac public key).
package main

import (
	"bufio"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"flag"
	"io"
	"log"
	"net"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	maxLine       = 256
	acceptTimeout = 10 * time.Second
	headerTimeout = 10 * time.Second
	pingInterval  = 25 * time.Second
	maxPending    = 1000 // phones waiting for a Mac, all Macs together (load.go: one Mac)

	// Whoever knows a Mac's id can dial it, and the relay can't see whom the Mac lets in. So a session costs its
	// Mac nothing (daily bytes, time) until the Mac has said this much, or the session is this old: a Mac
	// tells a phone it doesn't know next to nothing and hangs up within 20 s.
	provenBytes = 8 * 1000
	provenAfter = 30 * time.Second

	// Per source IP: at most this many open connections, and new connections refill at
	// ratePerMinute with a burst of rateBurst. Global cap on open connections.
	maxConnsPerIP = 32
	ratePerMinute = 60
	rateBurst     = 20
	maxConns      = 4000

	// Data limits (the relay pays for every byte it carries).
	sessionBytesPerSec = 1_000_000               // 8 Mbps per session, each direction
	idleTimeout        = 15 * time.Minute        // no bytes either way: close
	dailyBytesPerHost  = 20 * 1000 * 1000 * 1000 // 20 GB per Mac per day (UTC)

	maxPassBytes = 16384 // of a DIALP
)

type bucket struct {
	tokens float64
	last   time.Time
	open   int
}

// sourceKey groups addresses one party controls: an IPv4 address, or an IPv6 /64 (one customer
// usually gets a whole /64, so per-address limits would be trivially bypassed by rotating).
func sourceKey(ip string) string {
	a := net.ParseIP(ip)
	if a == nil {
		return ip
	}
	if v4 := a.To4(); v4 != nil {
		return v4.String()
	}
	return a.Mask(net.CIDRMask(64, 128)).String() + "/64"
}

type limiter struct {
	mu    sync.Mutex
	ips   map[string]*bucket
	total int
}

// admit reserves a slot for a new connection from ip; release must be called when it closes.
func (l *limiter) admit(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.total >= maxConns {
		return false
	}
	b := l.ips[ip]
	now := time.Now()
	if b == nil {
		b = &bucket{tokens: rateBurst, last: now}
		l.ips[ip] = b
	}
	b.tokens = min(rateBurst, b.tokens+now.Sub(b.last).Minutes()*ratePerMinute)
	b.last = now
	if b.tokens < 1 || b.open >= maxConnsPerIP {
		return false
	}
	b.tokens--
	b.open++
	l.total++
	return true
}

// connected reports whether a source (see sourceKey) has a connection open here.
func (l *limiter) connected(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	b := l.ips[ip]
	return b != nil && b.open > 0
}

func (l *limiter) release(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if b := l.ips[ip]; b != nil {
		b.open--
	}
	l.total--
}

// sweep forgets idle, fully refilled sources.
func (l *limiter) sweep() {
	l.mu.Lock()
	defer l.mu.Unlock()
	for ip, b := range l.ips {
		if b.open == 0 && time.Since(b.last) > 10*time.Minute {
			delete(l.ips, ip)
		}
	}
}

type hostConn struct {
	conn net.Conn
	mu   sync.Mutex // serialises writes
}

func (h *hostConn) send(line string) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	_, err := h.conn.Write([]byte(line + "\n"))
	return err
}

type waiting struct {
	hostID string
	phone  net.Conn
	reader *bufio.Reader // may hold bytes the phone already sent after its DIAL line
	ready  chan net.Conn
}

type relay struct {
	mu          sync.Mutex
	daily       map[string]int64 // host id → bytes today
	day         int
	hosts       map[string]*hostConn
	pending     map[string]*waiting
	perHost     map[string]*macLoad // host id → its phones (load.go)
	limits      *hostLimits
	bytes       atomic.Int64
	active      atomic.Int64
	tlsSessions atomic.Int64

	hostsRefused atomic.Int64         // Macs turned away by hostLimits
	dialsRefused atomic.Int64         // phones turned away: no such Mac here, or too many already
	said         map[string]time.Time // what sayAtMost wrote last
	tls          *tls.Config

	provenAfter time.Duration // provenAfter; shorter in tests

	*service // service.go
}

func newRelay() *relay {
	return &relay{hosts: map[string]*hostConn{}, pending: map[string]*waiting{}, perHost: map[string]*macLoad{}, limits: newHostLimits(),
		daily: map[string]int64{}, said: map[string]time.Time{}, provenAfter: provenAfter, service: newService()}
}

// sayAtMost logs a line unless it was logged within the last d: whoever dials can't fill the log. Only for lines
// from a small set, since each is remembered.
func (s *relay) sayAtMost(d time.Duration, line string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sayLocked(d, line)
}

func (s *relay) sayLocked(d time.Duration, line string) {
	if at, ok := s.said[line]; ok && time.Since(at) < d {
		return
	}
	if len(s.said) > 10_000 {
		clear(s.said)
	}
	s.said[line] = time.Now()
	log.Print(line)
}

var errDialP = errors.New("bad DIALP")

// readDialP parses "<host id> <n>" from a DIALP line and reads the n-byte pass after it.
func readDialP(r *bufio.Reader, arg string) (id string, pass []byte, err error) {
	id, nStr, ok := strings.Cut(arg, " ")
	if !ok || len(id) != 32 {
		return "", nil, errDialP
	}
	n, err := strconv.Atoi(nStr)
	if err != nil || n <= 0 || n > maxPassBytes || strconv.Itoa(n) != nStr {
		return "", nil, errDialP
	}
	pass = make([]byte, n)
	if _, err := io.ReadFull(r, pass); err != nil {
		return "", nil, err
	}
	return id, pass, nil
}

func hostID(pub []byte) string {
	sum := sha256.Sum256(pub)
	return hex.EncodeToString(sum[:16])
}

func readLine(r *bufio.Reader) (string, error) {
	var b strings.Builder
	for b.Len() <= maxLine {
		c, err := r.ReadByte()
		if err != nil {
			return "", err
		}
		if c == '\n' {
			return strings.TrimRight(b.String(), "\r"), nil
		}
		b.WriteByte(c)
	}
	return "", io.ErrShortBuffer
}

// prefixConn is a connection whose first bytes were already read into r (to tell TLS from plain).
type prefixConn struct {
	net.Conn
	r *bufio.Reader
}

func (p *prefixConn) Read(b []byte) (int, error) { return p.r.Read(b) }

func (s *relay) handle(c net.Conn) {
	if tc, ok := c.(*net.TCPConn); ok {
		tc.SetNoDelay(true)
		tc.SetKeepAlive(true)
		tc.SetKeepAlivePeriod(15 * time.Second)
	}
	c.SetReadDeadline(time.Now().Add(headerTimeout))
	// Same port for both: a TLS ClientHello starts with 0x16, the plain protocol with an ASCII verb.
	// Apps that know the relay speaks TLS use it (pinned key); older apps keep working in plain.
	secure := false
	if s.tls != nil {
		br := bufio.NewReaderSize(c, 4096)
		first, err := br.Peek(1)
		if err != nil {
			c.Close()
			return
		}
		pc := &prefixConn{Conn: c, r: br}
		if first[0] == 0x16 {
			tc := tls.Server(pc, s.tls)
			if err := tc.Handshake(); err != nil {
				c.Close()
				return
			}
			s.tlsSessions.Add(1)
			c = tc
			secure = true
		} else {
			c = pc
		}
	}
	// Small on purpose: every connection holds one, and the pipe reads past it into its own buffer.
	r := bufio.NewReaderSize(c, 4096)
	line, err := readLine(r)
	if err != nil {
		c.Close()
		return
	}
	verb, arg, _ := strings.Cut(line, " ")
	switch verb {
	case "HOST":
		s.serveHost(c, r, arg)
	case "DIAL":
		s.serveDial(c, r, arg, s.classify(nil))
	case "DIALP":
		id, pass, err := readDialP(r, arg)
		if err != nil {
			c.Close()
			return
		}
		s.serveDial(c, r, id, s.classify(pass))
	case "LEFT":
		s.serveLeft(c, arg)
	case "ACCEPT":
		s.serveAccept(c, r, arg)
	case "PUSH":
		s.servePush(c, r, arg, secure)
	default:
		c.Close()
	}
}

func (s *relay) serveHost(c net.Conn, r *bufio.Reader, pubB64 string) {
	pub, err := base64.RawURLEncoding.DecodeString(pubB64)
	if err != nil || len(pub) != ed25519.PublicKeySize {
		c.Close()
		return
	}
	nonce := make([]byte, 32)
	rand.Read(nonce)
	challenge := hex.EncodeToString(nonce)
	c.Write([]byte("CHALLENGE " + challenge + "\n"))
	sigLine, err := readLine(r)
	if err != nil {
		c.Close()
		return
	}
	sig, err := base64.RawURLEncoding.DecodeString(sigLine)
	if err != nil || !ed25519.Verify(pub, []byte("kite-relay:"+challenge), sig) {
		c.Write([]byte("ERR bad signature\n"))
		c.Close()
		return
	}
	id := hostID(pub)
	h := &hostConn{conn: c}
	source := sourceOf(c)
	s.mu.Lock()
	old := s.hosts[id]
	online := len(s.hosts)
	if old != nil {
		online--
	}
	if why := s.limits.admit(id, source, online); why != "" {
		s.mu.Unlock()
		s.hostsRefused.Add(1)
		h.send("ERR " + why)
		c.Close()
		return
	}
	if old != nil {
		old.conn.Close() // the same Mac reconnected; the newest control link wins
	}
	s.hosts[id] = h
	s.mu.Unlock()
	h.send("OK")
	log.Printf("host %s online", id[:8]) // never its address

	done := make(chan struct{})
	go func() {
		t := time.NewTicker(pingInterval)
		defer t.Stop()
		for {
			select {
			case <-done:
				return
			case <-t.C:
				if h.send("PING") != nil {
					c.Close()
					return
				}
			}
		}
	}()
	// The Mac sends nothing more on this link; reading just tells us when it goes away.
	c.SetReadDeadline(time.Time{})
	io.Copy(io.Discard, r)
	close(done)
	c.Close()
	s.mu.Lock()
	if s.hosts[id] == h {
		delete(s.hosts, id)
	}
	s.limits.done(id, source)
	s.mu.Unlock()
	log.Printf("host %s offline", id[:8])
}

func (s *relay) serveDial(phone net.Conn, r *bufio.Reader, id string, sess session) {
	if len(id) != 32 {
		phone.Close()
		return
	}
	sidBytes := make([]byte, 16)
	rand.Read(sidBytes)
	sid := hex.EncodeToString(sidBytes)
	w := &waiting{hostID: id, phone: phone, reader: r, ready: make(chan net.Conn, 1)}
	source := sourceOf(phone)

	s.mu.Lock()
	h := s.hosts[id]
	s.rollDay()
	over := h != nil && s.daily[id] >= dailyBytesPerHost
	if over {
		s.sayLocked(time.Hour, "host "+id[:8]+" over its daily relay allowance")
	}
	if h == nil || over || len(s.pending) >= maxPending || !s.wait(id, source) {
		s.mu.Unlock()
		s.dialsRefused.Add(1)
		phone.Close()
		return
	}
	s.pending[sid] = w
	s.mu.Unlock()
	waited, running := true, false
	defer func() {
		s.mu.Lock()
		delete(s.pending, sid)
		if running {
			s.leave(id, source)
		} else if waited {
			s.giveUp(id, source)
		}
		s.mu.Unlock()
		// A Mac that accepted after we gave up: close it so it isn't left waiting.
		select {
		case late := <-w.ready:
			late.Close()
		default:
		}
	}()

	if h.send("CONNECT "+sid) != nil {
		phone.Close()
		return
	}
	select {
	case mac := <-w.ready:
		s.mu.Lock()
		delete(s.pending, sid)
		running = s.run(id, source)
		waited = false
		s.mu.Unlock()
		if !running {
			s.dialsRefused.Add(1)
			phone.Close()
			mac.Close()
			return
		}
		phone.SetReadDeadline(time.Time{})
		s.pipe(id, phone, r, mac, sess)
	case <-time.After(acceptTimeout):
		phone.Close()
		// A Mac that accepts too late gets an unpaired connection; serveAccept closes it.
	}
}

func (s *relay) serveAccept(mac net.Conn, r *bufio.Reader, sid string) {
	mac.SetReadDeadline(time.Time{})
	// Hand over the Mac side; anything already buffered behind its ACCEPT line goes along with it.
	b := &bufferedConn{Conn: mac, r: r, closed: make(chan struct{})}
	s.mu.Lock()
	w := s.pending[sid]
	handed := false
	if w != nil {
		select {
		case w.ready <- b:
			handed = true
		default: // a second ACCEPT for the same session
		}
	}
	s.mu.Unlock()
	if !handed {
		mac.Close()
		return
	}
	<-b.closed // keep this connection counted against its source until the session ends
}

type bufferedConn struct {
	net.Conn
	r      *bufio.Reader
	once   sync.Once
	closed chan struct{}
}

func (b *bufferedConn) Close() error {
	b.once.Do(func() { close(b.closed) })
	return b.Conn.Close()
}

func (b *bufferedConn) Read(p []byte) (int, error) { return b.r.Read(p) }

func (s *relay) rollDay() {
	if d := time.Now().UTC().YearDay(); d != s.day {
		s.day = d
		s.daily = map[string]int64{}
		s.newDay()
	}
}

// carried counts what one session moved.
type carried struct {
	start     time.Time
	after     time.Duration
	moved     atomic.Int64 // both ways
	fromMac   atomic.Int64
	uncounted atomic.Int64 // not in the Mac's daily bytes yet
}

// proven: the Mac has let the phone in, as far as the relay can tell (provenBytes, provenAfter).
func (c *carried) proven() bool {
	return c.fromMac.Load() >= provenBytes || time.Since(c.start) >= c.after
}

// limited copies src to dst at most sessionBytesPerSec, closing after idleTimeout without data. A non-nil
// budget is shared by both directions; the copy stops before forwarding past it.
func (s *relay) limited(id string, dst net.Conn, src io.Reader, srcConn net.Conn, budget *atomic.Int64, c *carried, fromMac bool) int64 {
	buf := make([]byte, 32*1024)
	var total int64
	start := time.Now()
	for {
		srcConn.SetReadDeadline(time.Now().Add(idleTimeout))
		n, err := src.Read(buf)
		if n > 0 {
			if budget != nil && budget.Add(-int64(n)) < 0 {
				return total
			}
			if _, werr := dst.Write(buf[:n]); werr != nil {
				return total
			}
			total += int64(n)
			c.moved.Add(int64(n))
			if fromMac {
				c.fromMac.Add(int64(n))
			}
			c.uncounted.Add(int64(n))
			if c.proven() {
				s.mu.Lock()
				s.rollDay()
				s.daily[id] += c.uncounted.Swap(0)
				s.mu.Unlock()
			}
			// Pace to the per-session rate.
			if ahead := time.Duration(float64(total)/sessionBytesPerSec*float64(time.Second)) - time.Since(start); ahead > 0 {
				time.Sleep(ahead)
			}
		}
		if err != nil {
			return total
		}
	}
}

func (s *relay) pipe(id string, phone net.Conn, phoneReader *bufio.Reader, mac net.Conn, sess session) {
	s.active.Add(1)
	defer s.active.Add(-1)
	start := time.Now()
	var wg sync.WaitGroup
	c := carried{start: start, after: s.provenAfter}
	if sess.tx != "" {
		log.Printf("session %s started (host %s, tx %s)", sess.label, id[:8], sess.tx)
	} else {
		log.Printf("session %s started (host %s)", sess.label, id[:8])
	}
	budget, done := s.govern(id, sess, &c, func() {
		phone.Close()
		mac.Close()
	})
	defer done()
	wg.Add(2)
	copyHalf := func(dst net.Conn, src io.Reader, srcConn net.Conn, fromMac bool) {
		defer wg.Done()
		s.bytes.Add(s.limited(id, dst, src, srcConn, budget, &c, fromMac))
		// One side ended: end both, so neither waits forever.
		dst.Close()
		phone.Close()
		mac.Close()
	}
	go copyHalf(mac, phoneReader, phone, false)
	go copyHalf(phone, mac, mac, true)
	wg.Wait()
	d := time.Since(start)
	log.Printf("session %s ended after %s, %.1f MB (%.2f GB/hour)", sess.label, d.Round(time.Second), float64(c.moved.Load())/1e6,
		float64(c.moved.Load())/1e9/d.Hours())
}

func main() {
	addr := flag.String("listen", ":7443", "address to listen on (TCP, and UDP for the punch meeting point)")
	tlsCert := flag.String("tls-cert", "", "PEM certificate for TLS on the same port (apps pin its public key); empty: plain only")
	tlsKey := flag.String("tls-key", "", "PEM private key for -tls-cert")
	setUp := serviceFlags()
	flag.Parse()
	s := newRelay()
	if *tlsCert != "" {
		cert, err := tls.LoadX509KeyPair(*tlsCert, *tlsKey)
		if err != nil {
			log.Fatalf("tls: %v", err)
		}
		s.tls = &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13,
			NextProtos: []string{"skyhand-relay"}}
		if key := appKey(cert); key != "" {
			log.Printf("address for the Mac's settings: <this server's name>%s#%s", portSuffix(*addr), key)
		}
	}
	about := setUp(s)
	lim := &limiter{ips: map[string]*bucket{}}
	go func() {
		for range time.Tick(time.Minute) {
			lim.sweep()
			s.sweepService()
			s.mu.Lock()
			s.limits.sweep()
			s.mu.Unlock()
		}
	}()
	go servePunch(*addr, lim.connected)
	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("skyhand-relay listening on %s (tls %v%s)", *addr, s.tls != nil, about)
	go func() {
		for range time.Tick(5 * time.Minute) {
			s.mu.Lock()
			n := len(s.hosts)
			s.mu.Unlock()
			log.Printf("hosts online %d, active sessions %d, relayed %.1f MB, tls connections %d, refused: Macs %d, phones %d", n, s.active.Load(), float64(s.bytes.Load())/1e6, s.tlsSessions.Load(), s.hostsRefused.Load(), s.dialsRefused.Load())
			s.reportService()
		}
	}()
	for {
		c, err := ln.Accept()
		if err != nil {
			log.Print(err)
			time.Sleep(100 * time.Millisecond)
			continue
		}
		addr, _, _ := net.SplitHostPort(c.RemoteAddr().String())
		ip := sourceKey(addr)
		if !lim.admit(ip) {
			c.Close()
			continue
		}
		go func() {
			defer lim.release(ip)
			s.handle(c)
		}()
	}
}
