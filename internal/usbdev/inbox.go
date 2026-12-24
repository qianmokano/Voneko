package usbdev

import (
	"errors"
	"os"
	"sync"
	"time"
)

// ErrClosed is returned by reads and writes on a closed channel.
var ErrClosed = errors.New("usbdev: channel is closed")

// inbox buffers data produced by a background USB reader for a consumer that
// reads with a timeout. Each pushed chunk is kept separate so message-oriented
// channels (QMI) can return one message per read.
type inbox struct {
	mu       sync.Mutex
	chunks   [][]byte
	size     int
	limit    int
	err      error
	closed   bool
	notify   chan struct{}
	overflow int
}

func newInbox(limit int) *inbox {
	return &inbox{limit: limit, notify: make(chan struct{})}
}

func (box *inbox) wake() {
	close(box.notify)
	box.notify = make(chan struct{})
}

// push appends a chunk, dropping the oldest data beyond the size limit.
func (box *inbox) push(data []byte) {
	if len(data) == 0 {
		return
	}
	box.mu.Lock()
	defer box.mu.Unlock()
	if box.closed {
		return
	}
	box.chunks = append(box.chunks, append([]byte(nil), data...))
	box.size += len(data)
	for box.limit > 0 && box.size > box.limit && len(box.chunks) > 1 {
		box.size -= len(box.chunks[0])
		box.overflow += len(box.chunks[0])
		box.chunks = box.chunks[1:]
	}
	box.wake()
}

// fail records a terminal reader error; buffered data is still delivered first.
func (box *inbox) fail(err error) {
	box.mu.Lock()
	defer box.mu.Unlock()
	if box.err == nil {
		box.err = err
	}
	box.wake()
}

func (box *inbox) close() {
	box.mu.Lock()
	defer box.mu.Unlock()
	if !box.closed {
		box.closed = true
		box.wake()
	}
}

func (box *inbox) reset() {
	box.mu.Lock()
	defer box.mu.Unlock()
	box.chunks = nil
	box.size = 0
}

// read copies buffered data into p, waiting until deadline (zero waits
// forever). stream merges chunks; otherwise one read returns at most one
// chunk. It returns (0, errTimeout) when the deadline passes.
func (box *inbox) read(p []byte, deadline time.Time, stream bool, errTimeout error) (int, error) {
	for {
		box.mu.Lock()
		if box.closed {
			box.mu.Unlock()
			return 0, ErrClosed
		}
		if len(box.chunks) > 0 {
			count := 0
			for len(box.chunks) > 0 && count < len(p) {
				chunk := box.chunks[0]
				copied := copy(p[count:], chunk)
				count += copied
				box.size -= copied
				if copied < len(chunk) {
					box.chunks[0] = chunk[copied:]
					break
				}
				box.chunks = box.chunks[1:]
				if !stream {
					break
				}
			}
			box.mu.Unlock()
			return count, nil
		}
		if box.err != nil {
			err := box.err
			box.mu.Unlock()
			return 0, err
		}
		notify := box.notify
		box.mu.Unlock()

		if deadline.IsZero() {
			<-notify
			continue
		}
		wait := time.Until(deadline)
		if wait <= 0 {
			return 0, errTimeout
		}
		timer := time.NewTimer(wait)
		select {
		case <-notify:
			timer.Stop()
		case <-timer.C:
			return 0, errTimeout
		}
	}
}

// debugUSB traces QMI control traffic to stderr (VONEKO_USB_DEBUG=1).
var debugUSB = os.Getenv("VONEKO_USB_DEBUG") != ""
