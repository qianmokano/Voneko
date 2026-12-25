//go:build darwin

package ike

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"vocat/internal/netd"
)

type fakeUTUNHost struct {
	mu       sync.Mutex
	kernel   *os.File // the "kernel" end of the utun
	calls    []string
	closed   bool
	failStep string
}

func (host *fakeUTUNHost) record(call string) error {
	host.mu.Lock()
	defer host.mu.Unlock()
	host.calls = append(host.calls, call)
	if call == host.failStep {
		return errors.New("netd refused")
	}
	return nil
}

func (host *fakeUTUNHost) OpenUTUN(_ context.Context, unit int) (*os.File, string, error) {
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_DGRAM, 0)
	if err != nil {
		return nil, "", err
	}
	for _, fd := range fds {
		_ = syscall.SetNonblock(fd, true)
	}
	host.mu.Lock()
	host.kernel = os.NewFile(uintptr(fds[1]), "kernel")
	host.mu.Unlock()
	if unit < darwinTunnelUnitBase || unit >= darwinTunnelUnitBase+darwinTunnelUnitRange {
		return nil, "", errors.New("unit outside VoWiFi range")
	}
	return os.NewFile(uintptr(fds[0]), "utun"), "utun" + itoa(unit), host.record("open")
}

func itoa(value int) string {
	return string([]byte{byte('0' + value/100), byte('0' + value/10%10), byte('0' + value%10)})
}

func (host *fakeUTUNHost) ConfigureIPv4(_ context.Context, _, address, _ string, mtu int) error {
	return host.record("ipv4 " + address)
}

func (host *fakeUTUNHost) ConfigureIPv6(_ context.Context, _, address string, _, _ int) error {
	return host.record("ipv6 " + address)
}

func (host *fakeUTUNHost) AddScopedDefaultFamily(_ context.Context, _, family string) error {
	return host.record("route " + family)
}

func (host *fakeUTUNHost) Done() <-chan struct{} { return nil }

func (host *fakeUTUNHost) Close() error {
	host.mu.Lock()
	defer host.mu.Unlock()
	host.closed = true
	return nil
}

type channelRelay struct {
	outbound chan []byte
	inbound  chan []byte
}

func (relay *channelRelay) SendESP(ctx context.Context, packet []byte) error {
	select {
	case relay.outbound <- append([]byte(nil), packet...):
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (relay *channelRelay) ReceiveESP(ctx context.Context, buffer []byte) (int, error) {
	select {
	case packet := <-relay.inbound:
		return copy(buffer, packet), nil
	case <-ctx.Done():
		return 0, ctx.Err()
	}
}

func darwinTestConfig(relay NATTPacketRelay) ChildSAConfig {
	config := userspaceRouteTestConfig()
	config.Name = "vocattest"
	config.InboundSPI = 0x01020304
	config.OutboundSPI = 0x05060708
	config.Encryption = "aes-cbc-128"
	config.Integrity = "hmac-sha1-96"
	config.InboundEncKey = bytes.Repeat([]byte{1}, 16)
	config.InboundAuthKey = bytes.Repeat([]byte{2}, 20)
	config.OutboundEncKey = bytes.Repeat([]byte{3}, 16)
	config.OutboundAuthKey = bytes.Repeat([]byte{4}, 20)
	config.UDPEncapsulation = true
	config.Relay = relay
	return config
}

func udpPacket(source, destination net.IP, sourcePort, destinationPort uint16, payload []byte) []byte {
	packet := make([]byte, 28+len(payload))
	packet[0] = 0x45
	binary.BigEndian.PutUint16(packet[2:4], uint16(len(packet)))
	packet[8] = 64
	packet[9] = 17
	copy(packet[12:16], source.To4())
	copy(packet[16:20], destination.To4())
	binary.BigEndian.PutUint16(packet[20:22], sourcePort)
	binary.BigEndian.PutUint16(packet[22:24], destinationPort)
	binary.BigEndian.PutUint16(packet[24:26], uint16(8+len(payload)))
	copy(packet[28:], payload)
	return packet
}

func withFakeHost(t *testing.T, host *fakeUTUNHost) {
	t.Helper()
	previous := dialUTUNHost
	dialUTUNHost = func(context.Context) (utunHost, error) { return host, nil }
	t.Cleanup(func() { dialUTUNHost = previous })
}

func TestDarwinUserspaceTunnelForwardsBothWays(t *testing.T) {
	host := &fakeUTUNHost{}
	withFakeHost(t, host)
	relay := &channelRelay{outbound: make(chan []byte, 4), inbound: make(chan []byte, 4)}
	config := darwinTestConfig(relay)
	handle, err := darwinUserspaceInstaller{}.Install(context.Background(), config)
	if err != nil {
		t.Fatal(err)
	}
	if handle.(DataplaneEvidence).DataplaneMode() != "userspace" {
		t.Fatal("dataplane mode")
	}
	host.mu.Lock()
	calls := append([]string(nil), host.calls...)
	kernel := host.kernel
	host.mu.Unlock()
	if len(calls) != 3 || calls[1] != "ipv4 10.132.116.34" || calls[2] != "route inet" {
		t.Fatalf("netd calls = %v", calls)
	}

	// Outbound: a packet the kernel writes to the utun leaves as ESP.
	inner := config.InnerLocalIPv4
	pcscf := config.PCSCF[0]
	outbound := udpPacket(inner, pcscf, 5060, 5060, []byte("REGISTER"))
	if _, err := kernel.Write(append([]byte{0, 0, 0, 2}, outbound...)); err != nil {
		t.Fatal(err)
	}
	// Traffic outside the selectors is dropped, not forwarded.
	if _, err := kernel.Write(append([]byte{0, 0, 0, 2}, udpPacket(inner, net.IPv4(192, 0, 2, 1), 1, 2, nil)...)); err != nil {
		t.Fatal(err)
	}
	peerConfig := config
	peerConfig.InboundSPI, peerConfig.OutboundSPI = config.OutboundSPI, config.InboundSPI
	peerConfig.InboundEncKey, peerConfig.OutboundEncKey = config.OutboundEncKey, config.InboundEncKey
	peerConfig.InboundAuthKey, peerConfig.OutboundAuthKey = config.OutboundAuthKey, config.InboundAuthKey
	peerConfig.InitiatorSelectors, peerConfig.ResponderSelectors = config.ResponderSelectors, config.InitiatorSelectors
	peer, err := newESPTunnel(peerConfig, nil)
	if err != nil {
		t.Fatal(err)
	}
	select {
	case esp := <-relay.outbound:
		if binary.BigEndian.Uint32(esp[:4]) != config.OutboundSPI {
			t.Fatalf("outbound SPI %x", esp[:4])
		}
		cleartext, err := peer.open(esp)
		if err != nil || !bytes.Equal(cleartext, outbound) {
			t.Fatalf("peer decrypted %x, %v", cleartext, err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("no outbound ESP")
	}
	select {
	case esp := <-relay.outbound:
		t.Fatalf("out-of-selector packet forwarded: %x", esp)
	case <-time.After(100 * time.Millisecond):
	}

	// Inbound: ESP from the ePDG reaches the kernel with a utun header.
	response := udpPacket(pcscf, inner, 5060, 5060, []byte("200 OK"))
	esp, err := peer.seal(response)
	if err != nil {
		t.Fatal(err)
	}
	relay.inbound <- []byte{0xde, 0xad} // garbage is dropped
	relay.inbound <- esp
	buffer := make([]byte, 2048)
	_ = kernel.SetReadDeadline(time.Now().Add(2 * time.Second))
	count, err := kernel.Read(buffer)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(buffer[:count], append([]byte{0, 0, 0, 2}, response...)) {
		t.Fatalf("kernel received %x", buffer[:count])
	}

	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}
	host.mu.Lock()
	defer host.mu.Unlock()
	if !host.closed {
		t.Fatal("helper connection left open")
	}
}

func TestDarwinUserspaceInstallerRollsBack(t *testing.T) {
	host := &fakeUTUNHost{failStep: "route inet"}
	withFakeHost(t, host)
	relay := &channelRelay{outbound: make(chan []byte, 1), inbound: make(chan []byte, 1)}
	if _, err := (darwinUserspaceInstaller{}).Install(context.Background(), darwinTestConfig(relay)); err == nil {
		t.Fatal("install succeeded")
	}
	host.mu.Lock()
	defer host.mu.Unlock()
	if !host.closed {
		t.Fatal("helper connection not closed after failure")
	}
}

func TestDarwinUserspaceInstallerRequiresNATT(t *testing.T) {
	config := darwinTestConfig(&channelRelay{})
	config.UDPEncapsulation = false
	if _, err := (darwinUserspaceInstaller{}).Install(context.Background(), config); err == nil {
		t.Fatal("accepted a CHILD_SA without UDP encapsulation")
	}
}

func TestDarwinTunnelUnitRange(t *testing.T) {
	for _, name := range []string{"", "vocat0011223344", "vocatffffffffff"} {
		unit := darwinTunnelUnit(name)
		if unit < 900 || unit > 999 {
			t.Fatalf("unit %d for %q", unit, name)
		}
	}
}

// A peer that negotiated wildcard selectors must not get packets from
// addresses IKE didn't assign, nor reconfigure the host through the tunnel.
func TestDarwinUserspaceTunnelAppliesPacketPolicy(t *testing.T) {
	host := &fakeUTUNHost{}
	withFakeHost(t, host)
	relay := &channelRelay{outbound: make(chan []byte, 4), inbound: make(chan []byte, 4)}
	config := darwinTestConfig(relay)
	wildcard := []trafficSelector{{EndPort: 65535, StartIP: net.IPv4zero.To4(), EndIP: net.IPv4bcast.To4()}}
	config.InitiatorSelectors, config.ResponderSelectors = wildcard, wildcard
	installed, err := darwinUserspaceInstaller{}.Install(context.Background(), config)
	if err != nil {
		t.Fatal(err)
	}
	defer installed.Close(context.Background())
	handle := installed.(*darwinUserspaceHandle)

	pcscf := config.PCSCF[0]
	for _, source := range []net.IP{net.IPv4(192, 0, 2, 20), config.InnerLocalIPv4} {
		if _, err := host.kernel.Write(append([]byte{0, 0, 0, 2}, udpPacket(source, pcscf, 42000, 5060, []byte("x"))...)); err != nil {
			t.Fatal(err)
		}
	}
	peerConfig := config
	peerConfig.InboundSPI, peerConfig.OutboundSPI = config.OutboundSPI, config.InboundSPI
	peerConfig.InboundEncKey, peerConfig.OutboundEncKey = config.OutboundEncKey, config.InboundEncKey
	peerConfig.InboundAuthKey, peerConfig.OutboundAuthKey = config.OutboundAuthKey, config.InboundAuthKey
	peer, err := newESPTunnel(peerConfig, nil)
	if err != nil {
		t.Fatal(err)
	}
	select {
	case esp := <-relay.outbound:
		cleartext, err := peer.open(esp)
		if err != nil || !net.IP(cleartext[12:16]).Equal(config.InnerLocalIPv4) {
			t.Fatalf("forwarded %x, %v; want only the assigned source", cleartext, err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("no outbound ESP")
	}

	// Registered call audio goes to the recorder, not to the host.
	received := make(chan string, 1)
	release, ok := handle.registerIncomingRTP(&net.UDPAddr{IP: config.InnerLocalIPv4, Port: 40000}, func(_ *net.UDPAddr, payload []byte) bool {
		received <- string(payload)
		return true
	})
	if !ok {
		t.Fatal("RTP receiver was not registered")
	}
	defer release()
	packet := udpPacket(pcscf, config.InnerLocalIPv4, 30000, 40000, []byte("rtp"))
	binary.BigEndian.PutUint16(packet[10:12], ^uint16(checksumSum(0, packet[:20])))
	esp, err := peer.seal(packet)
	if err != nil {
		t.Fatal(err)
	}
	relay.inbound <- esp
	select {
	case payload := <-received:
		if payload != "rtp" {
			t.Fatalf("payload %q", payload)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("RTP was not delivered")
	}
}

type tooBigRelay struct{ channelRelay }

func (relay *tooBigRelay) SendESP(ctx context.Context, packet []byte) error {
	if len(packet) > 1000 {
		return &net.OpError{Op: "write", Err: os.NewSyscallError("sendto", syscall.EMSGSIZE)}
	}
	return relay.channelRelay.SendESP(ctx, packet)
}

func TestDarwinUserspaceTunnelSurvivesOversizedPacket(t *testing.T) {
	host := &fakeUTUNHost{}
	withFakeHost(t, host)
	relay := &tooBigRelay{channelRelay{outbound: make(chan []byte, 4), inbound: make(chan []byte, 4)}}
	config := darwinTestConfig(relay)
	handle, err := darwinUserspaceInstaller{}.Install(context.Background(), config)
	if err != nil {
		t.Fatal(err)
	}
	defer handle.Close(context.Background())
	for _, size := range []int{1100, 10} {
		packet := udpPacket(config.InnerLocalIPv4, config.PCSCF[0], 5060, 5060, make([]byte, size))
		if _, err := host.kernel.Write(append([]byte{0, 0, 0, 2}, packet...)); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case <-relay.outbound:
	case <-time.After(2 * time.Second):
		t.Fatal("the tunnel stopped after an oversized packet")
	}
}

func TestTunnelMTU(t *testing.T) {
	v4, v6 := net.IPv4(10, 0, 0, 1), net.ParseIP("2001:db8::1")
	for _, test := range []struct {
		config ChildSAConfig
		want   int
	}{
		{ChildSAConfig{InnerLocalIPv4: v4}, 1380},
		{ChildSAConfig{InnerLocalIPv4: v4, MTUCompatibility: true}, 1160},
		{ChildSAConfig{InnerLocalIPv4: v4, InnerLocalIPv6: v6, MTUCompatibility: true}, 1280},
	} {
		if got := tunnelMTU(test.config); got != test.want {
			t.Fatalf("tunnelMTU(%+v) = %d, want %d", test.config, got, test.want)
		}
	}
}

// helperSystem backs a real netd.Server with a fakeUTUNHost's descriptors.
type helperSystem struct {
	netd.System
	host fakeUTUNHost
}

func (system *helperSystem) OpenUTUN(unit int) (*os.File, string, error) {
	return system.host.OpenUTUN(context.Background(), unit)
}
func (*helperSystem) ConfigureIPv4(string, string, string, int) error { return nil }
func (*helperSystem) AddScopedDefault(string, string) error           { return nil }
func (*helperSystem) RemoveScopedDefault(string, string) error        { return nil }

func startHelper(t *testing.T, path string) (stop func()) {
	t.Helper()
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	server := &netd.Server{System: &helperSystem{}, Authorize: func(*net.UnixConn) error { return nil }}
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = server.Serve(ctx, listener)
	}()
	stop = func() { cancel(); <-done }
	t.Cleanup(stop)
	return stop
}

// An app update restarts vonekod and voneko-netd independently. vonekod may
// connect to the old helper just before it exits, or start while none listens.
func TestDarwinTunnelAcrossHelperRestart(t *testing.T) {
	directory, err := os.MkdirTemp("/tmp", "netd")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	path := filepath.Join(directory, "netd.sock")
	t.Setenv("VONEKO_NETD_SOCKET", path)
	install := func() (ChildSAHandle, error) {
		relay := &channelRelay{outbound: make(chan []byte, 1), inbound: make(chan []byte, 1)}
		return darwinUserspaceInstaller{}.Install(context.Background(), darwinTestConfig(relay))
	}

	stop := startHelper(t, path)
	handle, err := install()
	if err != nil {
		t.Fatal(err)
	}
	failures := handle.(DataplaneFailureNotifier).Failures()
	select {
	case err := <-failures:
		t.Fatalf("failed while the helper is running: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	stop()
	select {
	case err := <-failures:
		if err == nil || !strings.Contains(err.Error(), "voneko-netd disconnected") {
			t.Fatalf("failure = %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the tunnel did not fail when the helper stopped")
	}
	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}

	if _, err := install(); err == nil {
		t.Fatal("installed without a helper")
	}

	startHelper(t, path)
	handle, err = install()
	if err != nil {
		t.Fatalf("install on the restarted helper: %v", err)
	}
	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-handle.(DataplaneFailureNotifier).Failures():
		t.Fatalf("a plain Close reported a failure: %v", err)
	default:
	}
}
