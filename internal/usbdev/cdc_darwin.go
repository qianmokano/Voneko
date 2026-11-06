//go:build darwin

package usbdev

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sync"
	"time"

	"github.com/google/gousb"
)

const (
	// CDC encapsulated command requests used by Qualcomm QMI (as in the Linux
	// qmi_wwan / cdc-wdm drivers).
	requestSendEncapsulatedCommand = 0x00
	requestGetEncapsulatedResponse = 0x01
	notificationResponseAvailable  = 0x01

	maxEncapsulatedResponse = 4096
	// flushTimeout bounds each backlog probe at open; the modem NAKs
	// GET_ENCAPSULATED_RESPONSE while its queue is empty.
	flushTimeout   = 100 * time.Millisecond
	maxFlushFrames = 256
)

// CDCControl exchanges QMUX messages over CDC encapsulated commands on a QMI
// interface: writes become SEND_ENCAPSULATED_COMMAND, and each
// RESPONSE_AVAILABLE notification on the interrupt endpoint is answered by
// fetching exactly one response with GET_ENCAPSULATED_RESPONSE. The fetch is
// never speculative: with nothing pending the modem NAKs the request until the
// control timeout, which would stall the shared control pipe. Each Read
// returns at most one QMUX message. Reads past the deadline fail with
// os.ErrDeadlineExceeded.
type CDCControl struct {
	intf *Interface

	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup
	box    *inbox

	pending chan struct{}

	mu        sync.Mutex
	deadline  time.Time
	closeOnce sync.Once
}

// OpenCDCControl claims the QMI interface at path, asserts DTR (the modem only
// answers QMI once the host signals presence, matching qmi_wwan's
// QMI_WWAN_FLAG_DTR quirk) and starts listening for responses.
func OpenCDCControl(path string) (*CDCControl, error) {
	intf, err := Claim(path)
	if err != nil {
		return nil, err
	}
	control, err := newCDCControl(intf)
	if err != nil {
		_ = intf.Close()
		return nil, err
	}
	return control, nil
}

func newCDCControl(intf *Interface) (*CDCControl, error) {
	interruptAddress, ok := intf.info.Find(EndpointInterrupt, true)
	if !ok {
		return nil, fmt.Errorf("usbdev: %s has no interrupt endpoint", intf.path)
	}
	interrupt, err := intf.InEndpoint(interruptAddress)
	if err != nil {
		return nil, fmt.Errorf("usbdev: open %s interrupt endpoint: %w", intf.path, err)
	}
	_, _ = intf.ClassControlOut(requestSetControlLineState, LineDTR, nil)
	flushStaleResponses(intf)

	ctx, cancel := context.WithCancel(context.Background())
	control := &CDCControl{
		intf:    intf,
		ctx:     ctx,
		cancel:  cancel,
		box:     newInbox(4 << 20),
		pending: make(chan struct{}, 1024),
	}
	control.wg.Add(2)
	go control.notificationLoop(interrupt)
	go control.fetchLoop()
	return control, nil
}

// flushStaleResponses discards responses queued for an earlier session (for
// example one that exited before fetching them). Responses are fetched one
// per notification, so without this every later read would return the
// previous reply instead of its own.
func flushStaleResponses(intf *Interface) {
	buffer := make([]byte, maxEncapsulatedResponse)
	for range maxFlushFrames {
		count, err := intf.ClassControlInTimeout(requestGetEncapsulatedResponse, 0, buffer, flushTimeout)
		if err != nil || count <= 0 {
			return
		}
	}
}

func (control *CDCControl) notificationLoop(interrupt *gousb.InEndpoint) {
	defer control.wg.Done()
	// One notification per transfer: a buffer of exactly wMaxPacketSize.
	size := interrupt.Desc.MaxPacketSize
	if size <= 0 {
		size = 8
	}
	buffer := make([]byte, size)
	for {
		count, err := interrupt.ReadContext(control.ctx, buffer)
		if err != nil {
			if control.ctx.Err() != nil {
				return
			}
			if errors.Is(err, gousb.TransferStall) {
				continue
			}
			control.box.fail(fmt.Errorf("usbdev: QMI notification %s: %w", control.intf.path, err))
			return
		}
		if debugUSB {
			fmt.Fprintf(os.Stderr, "usbdev: interrupt %d bytes % x err=%v\n", count, buffer[:count], err)
		}
		// struct usb_cdc_notification: bmRequestType, bNotificationType, ...
		if count >= 2 && buffer[0] == 0xA1 && buffer[1] == notificationResponseAvailable {
			select {
			case control.pending <- struct{}{}:
			default:
				control.box.fail(fmt.Errorf("usbdev: QMI %s: response backlog overflow", control.intf.path))
				return
			}
		}
	}
}

// fetchLoop collects one encapsulated response per notification. It runs
// apart from the interrupt reader so notifications keep flowing while a fetch
// is in progress.
func (control *CDCControl) fetchLoop() {
	defer control.wg.Done()
	buffer := make([]byte, maxEncapsulatedResponse)
	for {
		select {
		case <-control.ctx.Done():
			return
		case <-control.pending:
		}
		count, err := control.intf.ClassControlIn(requestGetEncapsulatedResponse, 0, buffer)
		if err != nil {
			if control.ctx.Err() != nil {
				return
			}
			if errors.Is(err, gousb.ErrorNoDevice) {
				control.box.fail(fmt.Errorf("usbdev: QMI response %s: %w", control.intf.path, err))
				return
			}
			continue
		}
		if debugUSB {
			fmt.Fprintf(os.Stderr, "usbdev: response %d bytes % x\n", count, buffer[:min(count, 32)])
		}
		if count > 0 {
			control.box.push(buffer[:count])
		}
	}
}

// Write sends one QMUX message.
func (control *CDCControl) Write(p []byte) (int, error) {
	if control.ctx.Err() != nil {
		return 0, ErrClosed
	}
	count, err := control.intf.ClassControlOut(requestSendEncapsulatedCommand, 0, p)
	if debugUSB {
		fmt.Fprintf(os.Stderr, "usbdev: send % x => %d %v\n", p, count, err)
	}
	if err != nil {
		return count, fmt.Errorf("usbdev: QMI send %s: %w", control.intf.path, err)
	}
	return count, nil
}

// Read returns the next QMUX message, honouring the read deadline.
func (control *CDCControl) Read(p []byte) (int, error) {
	control.mu.Lock()
	deadline := control.deadline
	control.mu.Unlock()
	return control.box.read(p, deadline, false, os.ErrDeadlineExceeded)
}

// SetReadDeadline sets the absolute deadline for Read; zero disables it.
func (control *CDCControl) SetReadDeadline(deadline time.Time) error {
	control.mu.Lock()
	control.deadline = deadline
	control.mu.Unlock()
	return nil
}

// Close stops listening and releases the interface.
func (control *CDCControl) Close() error {
	control.closeOnce.Do(func() {
		control.cancel()
		control.wg.Wait()
		control.box.close()
		_ = control.intf.Close()
	})
	return nil
}
