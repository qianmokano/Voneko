// Package tunbridge moves raw-IP packets between a macOS utun interface and a
// modem's packet endpoints.
//
// utun frames every packet with a 4-byte big-endian address family (AF_INET
// or AF_INET6); the modem's raw-IP data endpoints carry bare IP packets. The
// bridge strips the header on the way out and adds it, from the IP version
// nibble, on the way in.
package tunbridge

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"sync"
	"sync/atomic"
)

// Darwin address families used in the utun header.
const (
	afINET  = 2
	afINET6 = 30
	// HeaderSize is the utun packet-information prefix.
	HeaderSize = 4
	// MaxPacket bounds one IP packet (above any cellular MTU).
	MaxPacket = 16384
)

// Packets is a packet-oriented modem data channel.
type Packets interface {
	ReadPacket(buffer []byte) (int, error)
	WritePacket(packet []byte) error
	Close() error
}

// Stats counts forwarded traffic.
type Stats struct {
	TxPackets, TxBytes uint64 // host → modem
	RxPackets, RxBytes uint64 // modem → host
	Dropped            uint64
}

// Bridge owns both ends; Close (or a failure on either side) closes them.
type Bridge struct {
	tun   io.ReadWriteCloser
	modem Packets

	done      chan struct{}
	closeOnce sync.Once
	errMu     sync.Mutex
	err       error
	wg        sync.WaitGroup

	txPackets, txBytes, rxPackets, rxBytes, dropped atomic.Uint64
}

// Start forwards traffic until Close or an I/O error.
func Start(tun io.ReadWriteCloser, modem Packets) *Bridge {
	bridge := &Bridge{tun: tun, modem: modem, done: make(chan struct{})}
	bridge.wg.Add(2)
	go bridge.hostToModem()
	go bridge.modemToHost()
	return bridge
}

// Done is closed once the bridge has stopped.
func (bridge *Bridge) Done() <-chan struct{} { return bridge.done }

// Err reports why the bridge stopped (nil after a plain Close).
func (bridge *Bridge) Err() error {
	bridge.errMu.Lock()
	defer bridge.errMu.Unlock()
	return bridge.err
}

// Stats returns the traffic counters.
func (bridge *Bridge) Stats() Stats {
	return Stats{
		TxPackets: bridge.txPackets.Load(), TxBytes: bridge.txBytes.Load(),
		RxPackets: bridge.rxPackets.Load(), RxBytes: bridge.rxBytes.Load(),
		Dropped: bridge.dropped.Load(),
	}
}

// Close stops forwarding, closes both ends and waits for the workers.
func (bridge *Bridge) Close() error {
	bridge.stop(nil)
	bridge.wg.Wait()
	return nil
}

func (bridge *Bridge) stop(cause error) {
	bridge.closeOnce.Do(func() {
		bridge.errMu.Lock()
		bridge.err = cause
		bridge.errMu.Unlock()
		close(bridge.done)
		_ = bridge.tun.Close()
		_ = bridge.modem.Close()
	})
}

func (bridge *Bridge) stopped() bool {
	select {
	case <-bridge.done:
		return true
	default:
		return false
	}
}

func (bridge *Bridge) hostToModem() {
	defer bridge.wg.Done()
	buffer := make([]byte, HeaderSize+MaxPacket)
	for {
		count, err := bridge.tun.Read(buffer)
		if err != nil {
			if !bridge.stopped() {
				bridge.stop(fmt.Errorf("read utun: %w", err))
			}
			return
		}
		packet, ok := Unframe(buffer[:count])
		if !ok {
			bridge.dropped.Add(1)
			continue
		}
		if err := bridge.modem.WritePacket(packet); err != nil {
			if !bridge.stopped() {
				bridge.stop(fmt.Errorf("write modem: %w", err))
			}
			return
		}
		bridge.txPackets.Add(1)
		bridge.txBytes.Add(uint64(len(packet)))
	}
}

func (bridge *Bridge) modemToHost() {
	defer bridge.wg.Done()
	buffer := make([]byte, HeaderSize+MaxPacket)
	for {
		count, err := bridge.modem.ReadPacket(buffer[HeaderSize:])
		if err != nil {
			if !bridge.stopped() {
				bridge.stop(fmt.Errorf("read modem: %w", err))
			}
			return
		}
		frame, ok := Frame(buffer[:HeaderSize+count])
		if !ok {
			bridge.dropped.Add(1)
			continue
		}
		if _, err := bridge.tun.Write(frame); err != nil {
			if bridge.stopped() {
				return
			}
			// utun rejects packets it cannot route (ENOBUFS, EINVAL); one bad
			// packet must not tear the call down.
			if errors.Is(err, io.ErrClosedPipe) || errors.Is(err, io.EOF) {
				bridge.stop(fmt.Errorf("write utun: %w", err))
				return
			}
			bridge.dropped.Add(1)
			continue
		}
		bridge.rxPackets.Add(1)
		bridge.rxBytes.Add(uint64(count))
	}
}

// Frame fills the first HeaderSize bytes of frame (which must already hold
// the IP packet after them) with the utun address family.
func Frame(frame []byte) ([]byte, bool) {
	if len(frame) <= HeaderSize {
		return nil, false
	}
	var family uint32
	switch frame[HeaderSize] >> 4 {
	case 4:
		family = afINET
	case 6:
		family = afINET6
	default:
		return nil, false
	}
	binary.BigEndian.PutUint32(frame[:HeaderSize], family)
	return frame, true
}

// Unframe strips the utun header, accepting only IPv4/IPv6 packets.
func Unframe(frame []byte) ([]byte, bool) {
	if len(frame) <= HeaderSize {
		return nil, false
	}
	family := binary.BigEndian.Uint32(frame[:HeaderSize])
	packet := frame[HeaderSize:]
	switch {
	case family == afINET && packet[0]>>4 == 4:
	case family == afINET6 && packet[0]>>4 == 6:
	default:
		return nil, false
	}
	return packet, true
}
