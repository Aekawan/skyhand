package main

// What this relay does with what the apps send for the hosted relay's sake: a pass, LEFT and PUSH. It asks for no pass,
// sets no time limit and sends no notifications, and it still answers, so that every version of the apps can use it.

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"strconv"
	"sync/atomic"
	"time"
)

const maxPushRequest = 8192

type service struct{}

func newService() *service { return &service{} }

// session is how a session appears in the log.
type session struct{ label, tx string }

// classify is given the pass of a DIALP, nil for a DIAL. The pass isn't looked at, kept or logged.
func (s *relay) classify(pass []byte) session { return session{label: "relayed"} }

// govern puts a session under limits of the relay's own: a budget of bytes for both directions together, or cut, which
// ends it. There are none here. done is called when the session is over.
func (s *relay) govern(id string, sess session, c *carried, cut func()) (budget *atomic.Int64, done func()) {
	return nil, func() {}
}

// serveLeft answers "LEFT <host id>": no limit.
func (s *relay) serveLeft(c net.Conn, id string) {
	defer c.Close()
	c.SetWriteDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprint(c, "LEFT -1\n")
}

// servePush reads the request to its end, so that closing never cuts the answer short, and turns it down. A
// notification reaches an iPhone only with the push key of the app's own developer.
func (s *relay) servePush(c net.Conn, r *bufio.Reader, arg string, secure bool) {
	defer c.Close()
	n, err := strconv.Atoi(arg)
	if err != nil || n < 0 || n > maxPushRequest {
		return
	}
	if _, err := io.CopyN(io.Discard, r, int64(n)); err != nil {
		return
	}
	c.SetWriteDeadline(time.Now().Add(5 * time.Second))
	fmt.Fprint(c, "ERR 503 relay: push is not set up on this relay\n")
}

func (s *relay) newDay()        {}
func (s *relay) sweepService()  {}
func (s *relay) reportService() {}

func serviceFlags() func(*relay) string { return func(*relay) string { return "" } }
