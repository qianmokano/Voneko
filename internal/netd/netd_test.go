package netd

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeSystem struct {
	mu         sync.Mutex
	configured []string
	routes     map[string]bool
	removed    []string
	peers      []*os.File
	owned      map[netip.Addr]bool
	ipsec      []IPsecPlan
	ipsecGone  []IPsecPlan
	ipsecErr   error
}

func (system *fakeSystem) ConfigureIPv6(iface, address string, prefix, _ int) error {
	system.mu.Lock()
	defer system.mu.Unlock()
	system.configured = append(system.configured, iface+" "+address+"/"+strconv.Itoa(prefix))
	return nil
}

func (system *fakeSystem) UTUNOwnsAddress(address netip.Addr) bool {
	system.mu.Lock()
	defer system.mu.Unlock()
	return system.owned[address]
}

func (system *fakeSystem) InstallIPsec(plan IPsecPlan) error {
	system.mu.Lock()
	defer system.mu.Unlock()
	if system.ipsecErr != nil {
		return system.ipsecErr
	}
	system.ipsec = append(system.ipsec, plan)
	return nil
}

func (system *fakeSystem) RemoveIPsec(plan IPsecPlan) error {
	system.mu.Lock()
	defer system.mu.Unlock()
	system.ipsecGone = append(system.ipsecGone, plan)
	return nil
}

func (system *fakeSystem) OpenUTUN(unit int) (*os.File, string, error) {
	reader, writer, err := os.Pipe()
	if err != nil {
		return nil, "", err
	}
	system.mu.Lock()
	system.peers = append(system.peers, writer)
	system.mu.Unlock()
	return reader, "utun" + strconv.Itoa(unit), nil
}

func (system *fakeSystem) ConfigureIPv4(iface, address, peer string, mtu int) error {
	system.mu.Lock()
	defer system.mu.Unlock()
	system.configured = append(system.configured, iface+" "+address+" "+peer)
	return nil
}

func (system *fakeSystem) AddScopedDefault(iface, family string) error {
	iface += " " + family
	system.mu.Lock()
	defer system.mu.Unlock()
	if system.routes == nil {
		system.routes = map[string]bool{}
	}
	system.routes[iface] = true
	return nil
}

func (system *fakeSystem) RemoveScopedDefault(iface, family string) error {
	iface += " " + family
	system.mu.Lock()
	defer system.mu.Unlock()
	delete(system.routes, iface)
	system.removed = append(system.removed, iface)
	return nil
}

func startServer(t *testing.T, system System, uid uint32, allowed bool) string {
	t.Helper()
	directory, err := os.MkdirTemp("/tmp", "netd")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	path := filepath.Join(directory, "netd.sock")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	uids := map[uint32]bool{}
	if allowed {
		uids[uid] = true
	}
	server := &Server{
		System:    system,
		Authorize: AllowUIDs(func(*net.UnixConn) (uint32, error) { return uid, nil }, uids),
	}
	done := make(chan struct{})
	go func() {
		_ = server.Serve(ctx, listener)
		close(done)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})
	return path
}

func TestClientOpensAndConfiguresUTUN(t *testing.T) {
	system := &fakeSystem{}
	path := startServer(t, system, 501, true)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client, err := Dial(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	file, name, err := client.OpenUTUN(ctx, 200)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if name != "utun200" {
		t.Fatalf("name = %q", name)
	}
	// The descriptor really crossed the socket: data written by the "kernel"
	// side arrives on it.
	system.mu.Lock()
	writer := system.peers[0]
	system.mu.Unlock()
	if _, err := writer.Write([]byte("pkt")); err != nil {
		t.Fatal(err)
	}
	buffer := make([]byte, 3)
	if _, err := file.Read(buffer); err != nil || string(buffer) != "pkt" {
		t.Fatalf("passed descriptor read %q %v", buffer, err)
	}

	if err := client.ConfigureIPv4(ctx, name, "10.1.2.3", "10.64.64.64", 1500); err != nil {
		t.Fatal(err)
	}
	if err := client.AddScopedDefault(ctx, name); err != nil {
		t.Fatal(err)
	}
	if err := client.ConfigureIPv4(ctx, "utun201", "10.1.2.3", "10.64.64.64", 1500); err == nil {
		t.Fatal("configured an interface this connection did not open")
	}
	if err := client.ConfigureIPv4(ctx, name, "not-an-ip", "10.64.64.64", 1500); err == nil {
		t.Fatal("accepted an invalid address")
	}
	if _, _, err := client.OpenUTUN(ctx, 5); err == nil {
		t.Fatal("accepted a reserved utun unit")
	}

	_ = client.Close()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		system.mu.Lock()
		cleaned := len(system.removed) == 1 && !system.routes[name+" inet"]
		system.mu.Unlock()
		if cleaned {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("scoped route was not removed after the client disconnected")
}

func TestServerRejectsUnknownUID(t *testing.T) {
	path := startServer(t, &fakeSystem{}, 502, false)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, err := Dial(ctx, path)
	if !errors.Is(err, ErrCallerRejected) {
		t.Fatalf("dial error = %v", err)
	}
	if hint := Explain(err).Error(); !strings.Contains(hint, "restart Voneko's background service") {
		t.Fatalf("hint = %s", hint)
	}
	if hint := Explain(errors.New("connect: no such file")).Error(); !strings.Contains(hint, "installed and running") {
		t.Fatalf("connect hint = %s", hint)
	}
}

func TestRequestValidation(t *testing.T) {
	valid := []Request{
		{Op: OpPing},
		{Op: OpOpenUTUN, Unit: 100},
		{Op: OpConfigureIPv4, Interface: "utun100", Address: "100.64.0.2", Peer: "100.64.0.1"},
		{Op: OpAddScopedDefault, Interface: "utun100"},
	}
	for _, request := range valid {
		if err := request.validate(); err != nil {
			t.Errorf("%+v rejected: %v", request, err)
		}
	}
	invalid := []Request{
		{Op: "exec"},
		{Op: OpOpenUTUN, Unit: 1000},
		{Op: OpConfigureIPv4, Interface: "en0", Address: "100.64.0.2", Peer: "100.64.0.1"},
		{Op: OpConfigureIPv4, Interface: "utun100", Address: "::1", Peer: "100.64.0.1"},
		{Op: OpConfigureIPv4, Interface: "utun100", Address: "100.64.0.2", Peer: "100.64.0.1", MTU: 100},
		{Op: OpAddScopedDefault, Interface: "utun100; rm -rf /"},
	}
	for _, request := range invalid {
		if err := request.validate(); err == nil {
			t.Errorf("%+v accepted", request)
		}
	}
}

// serveAt runs a helper on path until the returned stop function has returned,
// so a test can restart the helper the way launchd does after an update.
func serveAt(t *testing.T, path string, system System) (stop func()) {
	t.Helper()
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	server := &Server{System: system, Authorize: func(*net.UnixConn) error { return nil }}
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = server.Serve(ctx, listener)
	}()
	stop = func() { cancel(); <-done }
	t.Cleanup(stop)
	return stop
}

func shortSocketPath(t *testing.T) string {
	t.Helper()
	directory, err := os.MkdirTemp("/tmp", "netd")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	return filepath.Join(directory, "netd.sock")
}

func TestClientNoticesHelperRestart(t *testing.T) {
	path := shortSocketPath(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	old := &fakeSystem{}
	stop := serveAt(t, path, old)
	client, err := Dial(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	file, name, err := client.OpenUTUN(ctx, 200)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if err := client.AddScopedDefault(ctx, name); err != nil {
		t.Fatal(err)
	}
	select {
	case <-client.Done():
		t.Fatal("done while the helper is running")
	case <-time.After(50 * time.Millisecond):
	}

	// The client is idle here; it must still notice.
	stop()
	select {
	case <-client.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("an idle client did not notice that the helper stopped")
	}
	if len(old.removed) != 1 || old.removed[0] != "utun200 inet" {
		t.Fatalf("routes removed on shutdown = %v", old.removed)
	}
	if err := client.AddScopedDefault(ctx, name); err == nil {
		t.Fatal("a call on a dead connection succeeded")
	}
	if _, err := Dial(ctx, path); err == nil {
		t.Fatal("dialed a stopped helper")
	}

	serveAt(t, path, &fakeSystem{})
	again, err := Dial(ctx, path)
	if err != nil {
		t.Fatalf("dial the restarted helper: %v", err)
	}
	_ = again.Close()
	select {
	case <-again.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("Close did not end the connection")
	}
}

func TestClientHangsUpAfterTimeout(t *testing.T) {
	path := shortSocketPath(t)
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close() // accepts into the backlog, never answers
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if _, err := Dial(ctx, path); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("err = %v", err)
	}
}
