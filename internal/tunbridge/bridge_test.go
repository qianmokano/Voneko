package tunbridge

import (
	"bytes"
	"errors"
	"net"
	"sync"
	"testing"
	"time"
)

func TestFrameUnframe(t *testing.T) {
	ipv4 := []byte{0x45, 0, 0, 20}
	frame, ok := Frame(append(make([]byte, HeaderSize), ipv4...))
	if !ok || !bytes.Equal(frame[:4], []byte{0, 0, 0, 2}) {
		t.Fatalf("IPv4 frame = %x, %v", frame, ok)
	}
	packet, ok := Unframe(frame)
	if !ok || !bytes.Equal(packet, ipv4) {
		t.Fatalf("unframe = %x, %v", packet, ok)
	}
	ipv6 := []byte{0x60, 0, 0, 0}
	frame, ok = Frame(append(make([]byte, HeaderSize), ipv6...))
	if !ok || !bytes.Equal(frame[:4], []byte{0, 0, 0, 30}) {
		t.Fatalf("IPv6 frame = %x, %v", frame, ok)
	}
	if _, ok := Frame([]byte{0, 0, 0, 0, 0x10}); ok {
		t.Fatal("accepted non-IP packet")
	}
	if _, ok := Unframe([]byte{0, 0, 0, 2, 0x60}); ok {
		t.Fatal("accepted family/version mismatch")
	}
	if _, ok := Unframe([]byte{0, 0, 0, 2}); ok {
		t.Fatal("accepted empty packet")
	}
}

type fakeModem struct {
	in      chan []byte
	mu      sync.Mutex
	written [][]byte
	closed  chan struct{}
	once    sync.Once
}

func newFakeModem() *fakeModem {
	return &fakeModem{in: make(chan []byte, 8), closed: make(chan struct{})}
}

func (modem *fakeModem) ReadPacket(buffer []byte) (int, error) {
	select {
	case packet := <-modem.in:
		return copy(buffer, packet), nil
	case <-modem.closed:
		return 0, errors.New("closed")
	}
}

func (modem *fakeModem) WritePacket(packet []byte) error {
	modem.mu.Lock()
	defer modem.mu.Unlock()
	modem.written = append(modem.written, append([]byte(nil), packet...))
	return nil
}

func (modem *fakeModem) Close() error {
	modem.once.Do(func() { close(modem.closed) })
	return nil
}

func (modem *fakeModem) packets() [][]byte {
	modem.mu.Lock()
	defer modem.mu.Unlock()
	return append([][]byte(nil), modem.written...)
}

// datagramPipe keeps packet boundaries like a utun descriptor.
func datagramPipe(t *testing.T) (*net.UnixConn, *net.UnixConn) {
	t.Helper()
	dir := t.TempDir()
	address := &net.UnixAddr{Name: dir + "/a", Net: "unixgram"}
	peerAddress := &net.UnixAddr{Name: dir + "/b", Net: "unixgram"}
	left, err := net.ListenUnixgram("unixgram", address)
	if err != nil {
		t.Fatal(err)
	}
	right, err := net.DialUnix("unixgram", peerAddress, address)
	if err != nil {
		t.Fatal(err)
	}
	return left, right
}

type connectedTun struct {
	*net.UnixConn
	peer *net.UnixAddr
}

func (tun connectedTun) Write(p []byte) (int, error) { return tun.WriteToUnix(p, tun.peer) }

func TestBridgeForwardsAndCloses(t *testing.T) {
	tunSide, host := datagramPipe(t)
	defer host.Close()
	tun := connectedTun{UnixConn: tunSide, peer: host.LocalAddr().(*net.UnixAddr)}
	modem := newFakeModem()
	bridge := Start(tun, modem)

	outbound := []byte{0, 0, 0, 2, 0x45, 1, 2, 3}
	if _, err := host.Write(outbound); err != nil {
		t.Fatal(err)
	}
	if _, err := host.Write([]byte{0, 0, 0, 2, 0x10}); err != nil { // dropped
		t.Fatal(err)
	}
	modem.in <- []byte{0x60, 9, 9}

	_ = host.SetReadDeadline(time.Now().Add(2 * time.Second))
	buffer := make([]byte, 64)
	count, err := host.Read(buffer)
	if err != nil {
		t.Fatal(err)
	}
	if want := []byte{0, 0, 0, 30, 0x60, 9, 9}; !bytes.Equal(buffer[:count], want) {
		t.Fatalf("host received %x, want %x", buffer[:count], want)
	}
	deadline := time.Now().Add(2 * time.Second)
	for len(modem.packets()) < 1 || bridge.Stats().Dropped < 1 {
		if time.Now().After(deadline) {
			t.Fatalf("modem packets %x, stats %+v", modem.packets(), bridge.Stats())
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got := modem.packets()[0]; !bytes.Equal(got, outbound[4:]) {
		t.Fatalf("modem received %x", got)
	}

	if err := bridge.Close(); err != nil {
		t.Fatal(err)
	}
	if bridge.Err() != nil {
		t.Fatalf("Err after Close = %v", bridge.Err())
	}
	select {
	case <-modem.closed:
	default:
		t.Fatal("modem not closed")
	}
}

func TestBridgeStopsOnModemFailure(t *testing.T) {
	tunSide, host := datagramPipe(t)
	defer host.Close()
	tun := connectedTun{UnixConn: tunSide, peer: host.LocalAddr().(*net.UnixAddr)}
	modem := newFakeModem()
	bridge := Start(tun, modem)
	_ = modem.Close()
	select {
	case <-bridge.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("bridge did not stop")
	}
	if bridge.Err() == nil {
		t.Fatal("expected failure cause")
	}
	_ = bridge.Close()
	if _, err := tunSide.Read(make([]byte, 1)); err == nil {
		t.Fatal("tun not closed")
	}
}
