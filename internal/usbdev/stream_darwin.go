//go:build darwin

package usbdev

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/google/gousb"
)

const (
	// CDC SET_CONTROL_LINE_STATE and its DTR/RTS bits.
	requestSetControlLineState = 0x22
	LineDTR                    = 0x01
	LineRTS                    = 0x02

	streamBufferLimit = 1 << 20
	writeTimeout      = 5 * time.Second
)

// BulkStream is a serial-like byte stream over an interface's bulk endpoint
// pair, used for AT ports. A background reader keeps the IN endpoint drained
// so URCs are never lost while no command is running. It satisfies the AT
// session transport: reads return (0, nil) when the read timeout passes.
type BulkStream struct {
	intf *Interface
	out  *gousb.OutEndpoint

	ctx    context.Context
	cancel context.CancelFunc
	done   chan struct{}
	box    *inbox

	mu          sync.Mutex
	readTimeout time.Duration
	closeOnce   sync.Once
}

// OpenBulkStream claims the interface at path and starts reading it. lineState
// is sent with SET_CONTROL_LINE_STATE (Quectel AT ports expect DTR|RTS, as the
// Linux option driver asserts on open); zero skips the request.
func OpenBulkStream(path string, lineState uint16) (*BulkStream, error) {
	intf, err := Claim(path)
	if err != nil {
		return nil, err
	}
	stream, err := newBulkStream(intf, lineState)
	if err != nil {
		_ = intf.Close()
		return nil, err
	}
	return stream, nil
}

func newBulkStream(intf *Interface, lineState uint16) (*BulkStream, error) {
	inAddress, okIn := intf.info.Find(EndpointBulk, true)
	outAddress, okOut := intf.info.Find(EndpointBulk, false)
	if !okIn || !okOut {
		return nil, fmt.Errorf("usbdev: %s has no bulk endpoint pair", intf.path)
	}
	in, err := intf.InEndpoint(inAddress)
	if err != nil {
		return nil, fmt.Errorf("usbdev: open %s IN endpoint: %w", intf.path, err)
	}
	out, err := intf.OutEndpoint(outAddress)
	if err != nil {
		return nil, fmt.Errorf("usbdev: open %s OUT endpoint: %w", intf.path, err)
	}
	if lineState != 0 {
		// Best effort: some firmwares stall class requests on vendor
		// interfaces but still answer AT.
		_, _ = intf.ClassControlOut(requestSetControlLineState, lineState, nil)
	}
	ctx, cancel := context.WithCancel(context.Background())
	stream := &BulkStream{
		intf:        intf,
		out:         out,
		ctx:         ctx,
		cancel:      cancel,
		done:        make(chan struct{}),
		box:         newInbox(streamBufferLimit),
		readTimeout: 100 * time.Millisecond,
	}
	go stream.readLoop(in)
	return stream, nil
}

func (stream *BulkStream) readLoop(in *gousb.InEndpoint) {
	defer close(stream.done)
	size := in.Desc.MaxPacketSize
	if size <= 0 {
		size = 512
	}
	buffer := make([]byte, size*8)
	for {
		count, err := in.ReadContext(stream.ctx, buffer)
		if count > 0 {
			stream.box.push(buffer[:count])
		}
		if err != nil {
			if stream.ctx.Err() != nil {
				return
			}
			if errors.Is(err, gousb.TransferStall) {
				continue
			}
			stream.box.fail(fmt.Errorf("usbdev: read %s: %w", stream.intf.path, err))
			return
		}
	}
}

// Read returns buffered input, waiting up to the read timeout.
func (stream *BulkStream) Read(p []byte) (int, error) {
	stream.mu.Lock()
	timeout := stream.readTimeout
	stream.mu.Unlock()
	var deadline time.Time
	if timeout > 0 {
		deadline = time.Now().Add(timeout)
	}
	return stream.box.read(p, deadline, true, nil)
}

// Write sends p on the bulk OUT endpoint.
func (stream *BulkStream) Write(p []byte) (int, error) {
	if stream.ctx.Err() != nil {
		return 0, ErrClosed
	}
	ctx, cancel := context.WithTimeout(stream.ctx, writeTimeout)
	defer cancel()
	count, err := stream.out.WriteContext(ctx, p)
	if err != nil {
		return count, fmt.Errorf("usbdev: write %s: %w", stream.intf.path, err)
	}
	return count, nil
}

// SetReadTimeout sets how long Read waits for input; zero or negative waits
// indefinitely.
func (stream *BulkStream) SetReadTimeout(timeout time.Duration) error {
	stream.mu.Lock()
	stream.readTimeout = timeout
	stream.mu.Unlock()
	return nil
}

// Drain is a no-op: bulk writes complete synchronously.
func (stream *BulkStream) Drain() error { return nil }

// ResetInputBuffer discards buffered input.
func (stream *BulkStream) ResetInputBuffer() error {
	stream.box.reset()
	return nil
}

// Close stops the reader and releases the interface.
func (stream *BulkStream) Close() error {
	stream.closeOnce.Do(func() {
		stream.cancel()
		<-stream.done
		stream.box.close()
		_ = stream.intf.Close()
	})
	return nil
}
