//go:build darwin

package device

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"vocat/internal/modem"
	"vocat/internal/netd"
	"vocat/internal/tunbridge"
)

type fakeWDS struct {
	raw        bool
	setRaw     int
	started    int
	stopped    []uint32
	stopAny    int
	connected  bool
	runtime    qmiIPv4Settings
	runtimeErr error
	closed     bool
}

func (session *fakeWDS) Start(context.Context, string, string, string, uint8, uint8) (uint32, error) {
	session.started++
	session.connected = true
	return 77, nil
}
func (session *fakeWDS) Stop(_ context.Context, handle uint32) error {
	session.stopped = append(session.stopped, handle)
	session.connected = false
	return nil
}
func (session *fakeWDS) StopAny(context.Context, bool) error     { session.stopAny++; return nil }
func (session *fakeWDS) Connected(context.Context) (bool, error) { return session.connected, nil }
func (session *fakeWDS) RawIP(context.Context) (bool, error)     { return session.raw, nil }
func (session *fakeWDS) SetRawIP(context.Context) error {
	session.setRaw++
	session.raw = true
	return nil
}
func (session *fakeWDS) Close() error { session.closed = true; return nil }
func (session *fakeWDS) RuntimeIPv4(context.Context) (qmiIPv4Settings, error) {
	return session.runtime, session.runtimeErr
}

type fakeHost struct {
	closed   bool
	readyErr error
}

func (host *fakeHost) Ready() error { return host.readyErr }
func (host *fakeHost) Close() error { host.closed = true; return nil }

func darwinDataFixture(t *testing.T, session *fakeWDS, hostErr error) (*Manager, *managedDevice, modem.Candidate, *[]qmiIPv4Settings, *[]*fakeHost) {
	t.Helper()
	opens := 0
	manager := &Manager{qmiDataOpener: func(context.Context, string) (qmiDataSession, error) {
		opens++
		if opens > 1 {
			t.Error("opened a second WDS session")
		}
		return session, nil
	}}
	var configured []qmiIPv4Settings
	var hosts []*fakeHost
	previous := openDataHostLink
	openDataHostLink = func(_ context.Context, candidate modem.Candidate, settings qmiIPv4Settings, _ func()) (dataHostLink, error) {
		if candidate.NetworkInterface != "utun321" {
			t.Errorf("host link for %q", candidate.NetworkInterface)
		}
		configured = append(configured, settings)
		if hostErr != nil {
			return nil, hostErr
		}
		host := &fakeHost{}
		hosts = append(hosts, host)
		return host, nil
	}
	t.Cleanup(func() { openDataHostLink = previous })
	candidate := modem.Candidate{ID: "usb-test", QMIControl: "usb:1-1:if4", NetworkInterface: "utun321"}
	return manager, &managedDevice{}, candidate, &configured, &hosts
}

func TestDarwinQMINetworkEnableAndDisable(t *testing.T) {
	session := &fakeWDS{runtime: qmiIPv4Settings{Address: "10.1.2.3", Prefix: 30, Gateway: "10.1.2.4", DNS: []string{"10.0.0.1"}, MTU: 1430}}
	manager, state, candidate, configured, hosts := darwinDataFixture(t, session, nil)

	result, err := manager.setQMINetwork(context.Background(), state, candidate, true, "internet", "IP", "", "", "NONE")
	if err != nil {
		t.Fatal(err)
	}
	if !result.Enabled || result.Interface != "utun321" || !strings.Contains(result.Detail, "10.1.2.3/30") {
		t.Fatalf("result = %+v", result)
	}
	if session.setRaw != 1 || session.stopAny != 1 || session.started != 1 {
		t.Fatalf("session = %+v", session)
	}
	if len(*configured) != 1 || (*configured)[0].Address != "10.1.2.3" {
		t.Fatalf("configured = %+v", *configured)
	}
	if state.dataSession == nil || state.dataSessionHandle != 77 || state.dataHost == nil {
		t.Fatalf("state = %+v", state)
	}

	// A repeated enable with a live call and host link is a no-op.
	if _, err := manager.setQMINetwork(context.Background(), state, candidate, true, "internet", "IP", "", "", "NONE"); err != nil {
		t.Fatal(err)
	}
	if session.started != 1 || len(*configured) != 1 {
		t.Fatalf("re-enable restarted the call: %+v", session)
	}

	if _, err := manager.setQMINetwork(context.Background(), state, candidate, false, "internet", "IP", "", "", "NONE"); err != nil {
		t.Fatal(err)
	}
	if !(*hosts)[0].closed || len(session.stopped) != 1 || session.stopped[0] != 77 || !session.closed {
		t.Fatalf("disable left state: host closed=%v session=%+v", (*hosts)[0].closed, session)
	}
	if state.dataSession != nil || state.dataHost != nil {
		t.Fatalf("state not cleared: %+v", state)
	}
}

func TestDarwinQMINetworkRebuildsDeadHostLink(t *testing.T) {
	session := &fakeWDS{raw: true, runtime: qmiIPv4Settings{Address: "10.1.2.3", Prefix: 32}}
	manager, state, candidate, configured, hosts := darwinDataFixture(t, session, nil)
	if _, err := manager.setQMINetwork(context.Background(), state, candidate, true, "", "IP", "", "", "NONE"); err != nil {
		t.Fatal(err)
	}
	(*hosts)[0].readyErr = errors.New("bridge stopped")
	if _, err := manager.setQMINetwork(context.Background(), state, candidate, true, "", "IP", "", "", "NONE"); err != nil {
		t.Fatal(err)
	}
	if session.started != 1 || len(*configured) != 2 || !(*hosts)[0].closed || state.dataHost != (*hosts)[1] {
		t.Fatalf("host link not rebuilt on the live call: session=%+v hosts=%d", session, len(*hosts))
	}
}

func TestDarwinQMINetworkFailsClosedWithoutRuntimeSettings(t *testing.T) {
	session := &fakeWDS{raw: true, runtimeErr: errors.New("no settings")}
	manager, state, candidate, configured, _ := darwinDataFixture(t, session, nil)
	_, err := manager.setQMINetwork(context.Background(), state, candidate, true, "", "IP", "", "", "NONE")
	if !errors.Is(err, ErrDataBackendUnavailable) {
		t.Fatalf("err = %v", err)
	}
	if len(*configured) != 0 || len(session.stopped) != 1 || !session.closed || state.dataSession != nil {
		t.Fatalf("not rolled back: session=%+v state=%+v", session, state)
	}
}

func TestDarwinQMINetworkRollsBackOnHostFailure(t *testing.T) {
	session := &fakeWDS{raw: true, runtime: qmiIPv4Settings{Address: "10.1.2.3", Prefix: 32}}
	manager, state, candidate, _, _ := darwinDataFixture(t, session, errors.New("netd unavailable"))
	_, err := manager.setQMINetwork(context.Background(), state, candidate, true, "", "IP", "", "", "NONE")
	if err == nil || !strings.Contains(err.Error(), "netd unavailable") {
		t.Fatalf("err = %v", err)
	}
	if len(session.stopped) != 1 || !session.closed || state.dataSession != nil || state.dataHost != nil {
		t.Fatalf("not rolled back: session=%+v state=%+v", session, state)
	}
}

func TestUTUNHelpers(t *testing.T) {
	if unit, err := utunUnit("utun321"); err != nil || unit != 321 {
		t.Fatalf("utunUnit = %d, %v", unit, err)
	}
	for _, name := range []string{"utun3", "utun1000", "en0", "utun../x"} {
		if _, err := utunUnit(name); err == nil {
			t.Fatalf("accepted %q", name)
		}
	}
	if peer := utunPeer(qmiIPv4Settings{Address: "10.0.0.2", Gateway: "10.0.0.1"}); peer != "10.0.0.1" {
		t.Fatalf("peer = %q", peer)
	}
	if peer := utunPeer(qmiIPv4Settings{Address: "10.0.0.2"}); peer != "10.0.0.2" {
		t.Fatalf("peer without gateway = %q", peer)
	}
	if utunMTU(1500) != 1500 || utunMTU(0) != 0 || utunMTU(65535) != 0 {
		t.Fatal("MTU clamp")
	}
}

func TestWriteCellularDNS(t *testing.T) {
	t.Setenv("VONEKO_DATA_DIR", t.TempDir())
	path, err := writeCellularDNS("utun321", []string{"10.0.0.1", "not-an-ip", " 2001:db8::1 "})
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Base(path) != "cellular-utun321.dns" {
		t.Fatalf("path = %s", path)
	}
	content, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(content) != "10.0.0.1\n2001:db8::1\n" {
		t.Fatalf("content = %q", content)
	}
	if _, err := writeCellularDNS("../etc", nil); err == nil {
		t.Fatal("accepted a path-like interface")
	}
}

// idlePipe is a modem data channel, and a utun, without traffic.
type idlePipe struct{ closed chan struct{} }

func (pipe idlePipe) Read([]byte) (int, error)       { <-pipe.closed; return 0, os.ErrClosed }
func (pipe idlePipe) Write(data []byte) (int, error) { return len(data), nil }
func (pipe idlePipe) ReadPacket(data []byte) (int, error) {
	return pipe.Read(data)
}
func (pipe idlePipe) WritePacket([]byte) error { return nil }
func (pipe idlePipe) Close() error             { close(pipe.closed); return nil }

func TestUTUNDataHostReportsHelperExit(t *testing.T) {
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
	ctx, stopHelper := context.WithCancel(context.Background())
	defer stopHelper()
	go func() {
		_ = (&netd.Server{Authorize: func(*net.UnixConn) error { return nil }}).Serve(ctx, listener)
	}()
	open := func() (*utunDataHost, chan struct{}) {
		helper, err := netd.Dial(ctx, path)
		if err != nil {
			t.Fatal(err)
		}
		host := &utunDataHost{
			helper: helper, name: "utun321", stop: make(chan struct{}),
			bridge: tunbridge.Start(idlePipe{make(chan struct{})}, idlePipe{make(chan struct{})}),
		}
		failed := make(chan struct{}, 1)
		go host.watch(func() { failed <- struct{}{} })
		return host, failed
	}

	closed, closedFailed := open()
	_ = closed.Close()
	select {
	case <-closedFailed:
		t.Fatal("a plain Close reported a failure")
	case <-time.After(50 * time.Millisecond):
	}

	host, failed := open()
	defer host.Close()
	stopHelper()
	select {
	case <-failed:
	case <-time.After(2 * time.Second):
		t.Fatal("helper exit not reported")
	}
	if err := host.Ready(); err == nil || !strings.Contains(err.Error(), "voneko-netd disconnected") {
		t.Fatalf("Ready = %v", err)
	}
}
