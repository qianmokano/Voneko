// Package qmimux shares one QMI control channel between several QMI clients
// in this process, the job libqmi's qmi-proxy does on Linux:
//
//   - CTL transaction IDs are rewritten so concurrent clients never collide;
//   - a client's CTL SYNC is answered locally instead of releasing every
//     client ID on the modem (which would kill the others' sessions);
//   - service messages are routed by (service, client ID), and broadcast
//     indications go to every connection holding a client of that service;
//   - client IDs a connection still holds when it closes are released.
//
// One real SYNC is sent when the mux starts, clearing client IDs left by an
// earlier process.
package qmimux

import (
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"sync"
	"time"
)

// Channel is the underlying message-oriented QMUX transport (one QMUX frame
// per read). Reads fail with an os.IsTimeout error after the read deadline.
type Channel interface {
	Read([]byte) (int, error)
	Write([]byte) (int, error)
	Close() error
	SetReadDeadline(time.Time) error
}

// ErrClosed is returned by operations on a closed connection or mux.
var ErrClosed = errors.New("qmimux: closed")

const (
	qmuxHeaderSize   = 6
	ctlHeaderSize    = 6
	serviceCTL       = 0x00
	broadcastClient  = 0xff
	ctlFlagResponse  = 0x01
	ctlFlagIndicate  = 0x02
	ctlGetClientID   = 0x0022
	ctlReleaseClient = 0x0023
	ctlRevokeClient  = 0x0024
	ctlSync          = 0x0027

	connQueueSize = 1024
	readPoll      = 200 * time.Millisecond
	maxFrameSize  = 1 << 16
)

type clientKey struct {
	service uint8
	client  uint8
}

type pendingCTL struct {
	conn        *Conn
	originalTxn uint8
	message     uint16
	request     []byte
}

// Mux multiplexes one Channel.
type Mux struct {
	channel Channel

	writeMu sync.Mutex

	mu      sync.Mutex
	conns   map[*Conn]struct{}
	owners  map[clientKey]*Conn
	pending map[uint8]pendingCTL
	nextTxn uint8
	closed  bool
	err     error

	done chan struct{}
}

// New starts multiplexing channel. It sends one CTL SYNC so client IDs left
// allocated by a previous process are released.
func New(channel Channel) *Mux {
	mux := &Mux{
		channel: channel,
		conns:   map[*Conn]struct{}{},
		owners:  map[clientKey]*Conn{},
		pending: map[uint8]pendingCTL{},
		done:    make(chan struct{}),
	}
	go mux.readLoop()
	_ = mux.sendInternalCTL(ctlSync, nil)
	return mux
}

// Open returns a new logical connection.
func (mux *Mux) Open() (*Conn, error) {
	mux.mu.Lock()
	defer mux.mu.Unlock()
	if mux.closed {
		return nil, ErrClosed
	}
	conn := &Conn{
		mux:    mux,
		queue:  make(chan []byte, connQueueSize),
		closed: make(chan struct{}),
	}
	mux.conns[conn] = struct{}{}
	return conn, nil
}

// Connections reports how many connections are open.
func (mux *Mux) Connections() int {
	mux.mu.Lock()
	defer mux.mu.Unlock()
	return len(mux.conns)
}

// Close stops the mux, fails every connection and closes the channel.
func (mux *Mux) Close() error {
	mux.fail(ErrClosed)
	<-mux.done
	return nil
}

func (mux *Mux) fail(err error) {
	mux.mu.Lock()
	if mux.closed {
		mux.mu.Unlock()
		return
	}
	mux.closed = true
	mux.err = err
	conns := make([]*Conn, 0, len(mux.conns))
	for conn := range mux.conns {
		conns = append(conns, conn)
	}
	mux.mu.Unlock()
	for _, conn := range conns {
		conn.fail(err)
	}
	_ = mux.channel.Close()
}

func (mux *Mux) readLoop() {
	defer close(mux.done)
	buffer := make([]byte, maxFrameSize)
	var pending []byte
	for {
		mux.mu.Lock()
		closed := mux.closed
		mux.mu.Unlock()
		if closed {
			return
		}
		_ = mux.channel.SetReadDeadline(time.Now().Add(readPoll))
		count, err := mux.channel.Read(buffer)
		if err != nil {
			if os.IsTimeout(err) {
				continue
			}
			mux.fail(fmt.Errorf("qmimux: read: %w", err))
			return
		}
		pending = append(pending, buffer[:count]...)
		for {
			frame, rest, ok := nextFrame(pending)
			if !ok {
				break
			}
			pending = rest
			mux.dispatch(frame)
		}
	}
}

// nextFrame splits one complete QMUX frame from data, resynchronising on the
// 0x01 interface-type byte.
func nextFrame(data []byte) (frame, rest []byte, ok bool) {
	for len(data) > 0 && data[0] != 0x01 {
		data = data[1:]
	}
	if len(data) < 3 {
		return nil, data, false
	}
	total := 1 + int(binary.LittleEndian.Uint16(data[1:3]))
	if total < qmuxHeaderSize {
		return nextFrame(data[1:])
	}
	if len(data) < total {
		return nil, data, false
	}
	frame = append([]byte(nil), data[:total]...)
	return frame, data[total:], true
}

func (mux *Mux) dispatch(frame []byte) {
	if len(frame) < qmuxHeaderSize {
		return
	}
	service, client := frame[4], frame[5]
	if service == serviceCTL {
		mux.dispatchCTL(frame)
		return
	}
	mux.mu.Lock()
	var targets []*Conn
	if client == broadcastClient {
		seen := map[*Conn]bool{}
		for key, owner := range mux.owners {
			if key.service == service && !seen[owner] {
				seen[owner] = true
				targets = append(targets, owner)
			}
		}
	} else if owner := mux.owners[clientKey{service, client}]; owner != nil {
		targets = append(targets, owner)
	}
	mux.mu.Unlock()
	for _, conn := range targets {
		conn.deliver(frame)
	}
}

func (mux *Mux) dispatchCTL(frame []byte) {
	if len(frame) < qmuxHeaderSize+ctlHeaderSize {
		return
	}
	flags := frame[6]
	txn := frame[7]
	message := binary.LittleEndian.Uint16(frame[8:10])
	tlvs := frame[qmuxHeaderSize+ctlHeaderSize:]

	if flags&ctlFlagIndicate != 0 {
		if message == ctlRevokeClient {
			if service, client, ok := clientTLV(tlvs); ok {
				mux.mu.Lock()
				delete(mux.owners, clientKey{service, client})
				mux.mu.Unlock()
			}
		}
		mux.mu.Lock()
		conns := make([]*Conn, 0, len(mux.conns))
		for conn := range mux.conns {
			conns = append(conns, conn)
		}
		mux.mu.Unlock()
		for _, conn := range conns {
			conn.deliver(frame)
		}
		return
	}
	if flags&ctlFlagResponse == 0 {
		return
	}
	mux.mu.Lock()
	entry, ok := mux.pending[txn]
	if ok {
		delete(mux.pending, txn)
	}
	if ok && resultSuccess(tlvs) {
		switch entry.message {
		case ctlGetClientID:
			if service, client, found := clientTLV(tlvs); found && entry.conn != nil {
				mux.owners[clientKey{service, client}] = entry.conn
			}
		case ctlReleaseClient:
			if service, client, found := clientTLV(entry.request); found {
				delete(mux.owners, clientKey{service, client})
			}
		}
	}
	mux.mu.Unlock()
	if !ok || entry.conn == nil {
		return
	}
	frame[7] = entry.originalTxn
	entry.conn.deliver(frame)
}

// clientTLV reads TLV 0x01 {service, client ID} used by GET/RELEASE/REVOKE.
func clientTLV(tlvs []byte) (service, client uint8, ok bool) {
	value, found := findTLV(tlvs, 0x01)
	if !found || len(value) < 2 {
		return 0, 0, false
	}
	return value[0], value[1], true
}

// resultSuccess reports whether the standard result TLV (0x02) is success.
func resultSuccess(tlvs []byte) bool {
	value, found := findTLV(tlvs, 0x02)
	return found && len(value) >= 2 && binary.LittleEndian.Uint16(value[0:2]) == 0
}

func findTLV(tlvs []byte, wanted uint8) ([]byte, bool) {
	for len(tlvs) >= 3 {
		kind := tlvs[0]
		length := int(binary.LittleEndian.Uint16(tlvs[1:3]))
		if len(tlvs) < 3+length {
			return nil, false
		}
		if kind == wanted {
			return tlvs[3 : 3+length], true
		}
		tlvs = tlvs[3+length:]
	}
	return nil, false
}

// allocateTxnLocked returns a CTL transaction ID not in flight. mux.mu must be
// held.
func (mux *Mux) allocateTxnLocked() (uint8, error) {
	for range 255 {
		mux.nextTxn++
		if mux.nextTxn == 0 {
			mux.nextTxn = 1
		}
		if _, busy := mux.pending[mux.nextTxn]; !busy {
			return mux.nextTxn, nil
		}
	}
	return 0, errors.New("qmimux: no free CTL transaction IDs")
}

// writeCTL forwards a CTL request with a mux-unique transaction ID.
func (mux *Mux) writeCTL(conn *Conn, frame []byte) error {
	tlvs := frame[qmuxHeaderSize+ctlHeaderSize:]
	message := binary.LittleEndian.Uint16(frame[8:10])
	mux.writeMu.Lock()
	defer mux.writeMu.Unlock()
	mux.mu.Lock()
	if mux.closed {
		mux.mu.Unlock()
		return ErrClosed
	}
	txn, err := mux.allocateTxnLocked()
	if err != nil {
		mux.mu.Unlock()
		return err
	}
	original := frame[7]
	mux.pending[txn] = pendingCTL{conn: conn, originalTxn: original, message: message, request: append([]byte(nil), tlvs...)}
	mux.mu.Unlock()
	rewritten := append([]byte(nil), frame...)
	rewritten[7] = txn
	if _, err := mux.channel.Write(rewritten); err != nil {
		mux.mu.Lock()
		delete(mux.pending, txn)
		mux.mu.Unlock()
		return err
	}
	return nil
}

func (mux *Mux) writeService(frame []byte) error {
	mux.writeMu.Lock()
	defer mux.writeMu.Unlock()
	mux.mu.Lock()
	closed := mux.closed
	mux.mu.Unlock()
	if closed {
		return ErrClosed
	}
	_, err := mux.channel.Write(frame)
	return err
}

// sendInternalCTL issues a CTL request whose response nobody waits for.
func (mux *Mux) sendInternalCTL(message uint16, tlvs []byte) error {
	return mux.writeCTL(nil, buildCTLFrame(0x00, 0, message, tlvs))
}

func buildCTLFrame(flags, txn uint8, message uint16, tlvs []byte) []byte {
	total := qmuxHeaderSize + ctlHeaderSize + len(tlvs)
	frame := make([]byte, total)
	frame[0] = 0x01
	binary.LittleEndian.PutUint16(frame[1:3], uint16(total-1))
	if flags&(ctlFlagResponse|ctlFlagIndicate) != 0 {
		frame[3] = 0x80
	}
	frame[4] = serviceCTL
	frame[5] = 0
	frame[6] = flags
	frame[7] = txn
	binary.LittleEndian.PutUint16(frame[8:10], message)
	binary.LittleEndian.PutUint16(frame[10:12], uint16(len(tlvs)))
	copy(frame[12:], tlvs)
	return frame
}

func (mux *Mux) releaseConn(conn *Conn) {
	mux.mu.Lock()
	delete(mux.conns, conn)
	var owned []clientKey
	for key, owner := range mux.owners {
		if owner == conn {
			owned = append(owned, key)
		}
	}
	for txn, entry := range mux.pending {
		if entry.conn == conn {
			entry.conn = nil
			mux.pending[txn] = entry
		}
	}
	closed := mux.closed
	mux.mu.Unlock()
	if closed {
		return
	}
	for _, key := range owned {
		_ = mux.sendInternalCTL(ctlReleaseClient, []byte{0x01, 0x02, 0x00, key.service, key.client})
	}
}

// Conn is one logical QMI channel. It satisfies the vendored QMI library's
// Transport interface.
type Conn struct {
	mux *Mux

	queue  chan []byte
	closed chan struct{}

	mu       sync.Mutex
	deadline time.Time
	err      error
	once     sync.Once
	partial  []byte
	dropped  uint64
}

func (conn *Conn) deliver(frame []byte) {
	select {
	case <-conn.closed:
		return
	default:
	}
	select {
	case conn.queue <- append([]byte(nil), frame...):
	default:
		conn.mu.Lock()
		conn.dropped++
		conn.mu.Unlock()
	}
}

func (conn *Conn) fail(err error) {
	conn.mu.Lock()
	if conn.err == nil {
		conn.err = err
	}
	conn.mu.Unlock()
	conn.once.Do(func() { close(conn.closed) })
}

// Write sends one QMUX frame.
func (conn *Conn) Write(frame []byte) (int, error) {
	select {
	case <-conn.closed:
		return 0, conn.closedErr()
	default:
	}
	if len(frame) < qmuxHeaderSize || frame[0] != 0x01 {
		return 0, errors.New("qmimux: not a QMUX frame")
	}
	if frame[4] != serviceCTL {
		if err := conn.mux.writeService(frame); err != nil {
			return 0, err
		}
		return len(frame), nil
	}
	if len(frame) < qmuxHeaderSize+ctlHeaderSize {
		return 0, errors.New("qmimux: short CTL frame")
	}
	if binary.LittleEndian.Uint16(frame[8:10]) == ctlSync {
		// Answer locally: a real SYNC would release every client on the
		// modem, including other connections' sessions.
		conn.deliver(buildCTLFrame(ctlFlagResponse, frame[7], ctlSync, []byte{0x02, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00}))
		return len(frame), nil
	}
	if err := conn.mux.writeCTL(conn, frame); err != nil {
		return 0, err
	}
	return len(frame), nil
}

// Read returns the next frame for this connection, honouring the deadline.
func (conn *Conn) Read(p []byte) (int, error) {
	conn.mu.Lock()
	if len(conn.partial) > 0 {
		count := copy(p, conn.partial)
		conn.partial = conn.partial[count:]
		conn.mu.Unlock()
		return count, nil
	}
	deadline := conn.deadline
	conn.mu.Unlock()

	var timeout <-chan time.Time
	if !deadline.IsZero() {
		wait := time.Until(deadline)
		if wait <= 0 {
			return 0, os.ErrDeadlineExceeded
		}
		timer := time.NewTimer(wait)
		defer timer.Stop()
		timeout = timer.C
	}
	select {
	case frame := <-conn.queue:
		count := copy(p, frame)
		if count < len(frame) {
			conn.mu.Lock()
			conn.partial = frame[count:]
			conn.mu.Unlock()
		}
		return count, nil
	case <-conn.closed:
		return 0, conn.closedErr()
	case <-timeout:
		return 0, os.ErrDeadlineExceeded
	}
}

func (conn *Conn) closedErr() error {
	conn.mu.Lock()
	defer conn.mu.Unlock()
	if conn.err != nil {
		return conn.err
	}
	return ErrClosed
}

// SetReadDeadline sets the absolute read deadline; zero disables it.
func (conn *Conn) SetReadDeadline(deadline time.Time) error {
	conn.mu.Lock()
	conn.deadline = deadline
	conn.mu.Unlock()
	return nil
}

// Close ends the connection and releases client IDs it still holds.
func (conn *Conn) Close() error {
	alreadyClosed := true
	conn.once.Do(func() {
		alreadyClosed = false
		close(conn.closed)
	})
	if !alreadyClosed {
		conn.mux.releaseConn(conn)
	}
	return nil
}
