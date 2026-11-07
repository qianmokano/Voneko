//go:build darwin

package usbdev

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"github.com/google/gousb"
)

// MaxPacketSize bounds one raw-IP packet (above any cellular MTU).
const MaxPacketSize = 16384

// PacketPipe moves raw-IP packets over a QMI interface's bulk endpoints: one
// USB transfer per IP packet, delimited by a short or zero-length packet as
// with Linux qmi_wwan in raw-IP mode. It shares the interface claim with the
// CDC control channel.
type PacketPipe struct {
	intf          *Interface
	in            *gousb.InEndpoint
	out           *gousb.OutEndpoint
	maxPacketSize int

	ctx       context.Context
	cancel    context.CancelFunc
	writeMu   sync.Mutex
	closeOnce sync.Once
}

// OpenPacketPipe claims the interface at path for raw-IP data.
func OpenPacketPipe(path string) (*PacketPipe, error) {
	intf, err := Claim(path)
	if err != nil {
		return nil, err
	}
	inAddress, okIn := intf.info.Find(EndpointBulk, true)
	outAddress, okOut := intf.info.Find(EndpointBulk, false)
	if !okIn || !okOut {
		_ = intf.Close()
		return nil, fmt.Errorf("usbdev: %s has no bulk data endpoints", path)
	}
	in, err := intf.InEndpoint(inAddress)
	if err != nil {
		_ = intf.Close()
		return nil, err
	}
	out, err := intf.OutEndpoint(outAddress)
	if err != nil {
		_ = intf.Close()
		return nil, err
	}
	maxPacket := out.Desc.MaxPacketSize
	if maxPacket <= 0 {
		maxPacket = 512
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &PacketPipe{intf: intf, in: in, out: out, maxPacketSize: maxPacket, ctx: ctx, cancel: cancel}, nil
}

// ReadPacket receives one packet into buffer (at least MaxPacketSize bytes).
// Zero-length transfers are skipped.
func (pipe *PacketPipe) ReadPacket(buffer []byte) (int, error) {
	for {
		count, err := pipe.in.ReadContext(pipe.ctx, buffer)
		if err != nil {
			if pipe.ctx.Err() != nil {
				return 0, ErrClosed
			}
			if errors.Is(err, gousb.TransferStall) {
				continue
			}
			return count, fmt.Errorf("usbdev: data read %s: %w", pipe.intf.path, err)
		}
		if count > 0 {
			return count, nil
		}
	}
}

// WritePacket sends one packet, terminating it with a zero-length transfer
// when its length is a multiple of the endpoint packet size.
func (pipe *PacketPipe) WritePacket(packet []byte) error {
	if len(packet) == 0 {
		return nil
	}
	pipe.writeMu.Lock()
	defer pipe.writeMu.Unlock()
	ctx, cancel := context.WithTimeout(pipe.ctx, writeTimeout)
	defer cancel()
	if _, err := pipe.out.WriteContext(ctx, packet); err != nil {
		if pipe.ctx.Err() != nil {
			return ErrClosed
		}
		return fmt.Errorf("usbdev: data write %s: %w", pipe.intf.path, err)
	}
	if len(packet)%pipe.maxPacketSize == 0 {
		if _, err := pipe.out.WriteContext(ctx, nil); err != nil {
			return fmt.Errorf("usbdev: data ZLP %s: %w", pipe.intf.path, err)
		}
	}
	return nil
}

// Close cancels pending transfers and releases the interface handle.
func (pipe *PacketPipe) Close() error {
	pipe.closeOnce.Do(func() {
		pipe.cancel()
		_ = pipe.intf.Close()
	})
	return nil
}
