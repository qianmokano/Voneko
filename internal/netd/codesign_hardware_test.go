//go:build darwin && hardware

package netd

import (
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Run with a client that dials the socket path in its first argument and was
// signed by a real team, e.g. codesign -s "Apple Development: …" -i com.vocat.agent:
//
//	VOCAT_SIGNED_CLIENT=/tmp/client VOCAT_TEAM=ABCDE12345 go test -tags hardware -run SignedClient ./internal/netd
func TestRequireCodeSignatureAcceptsSignedClient(t *testing.T) {
	client, team := os.Getenv("VOCAT_SIGNED_CLIENT"), os.Getenv("VOCAT_TEAM")
	if client == "" || team == "" {
		t.Skip("VOCAT_SIGNED_CLIENT and VOCAT_TEAM not set")
	}
	directory, err := os.MkdirTemp("/tmp", "netd-sign")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	path := filepath.Join(directory, "s.sock")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	cmd := exec.Command(client, path)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cmd.Wait() }()
	conn, err := listener.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	for identifier, want := range map[string]bool{CallerIdentifier: true, "com.vocat.other": false} {
		requirement, err := CallerRequirement(team, identifier)
		if err != nil {
			t.Fatal(err)
		}
		if err := RequireCodeSignature(requirement)(conn); (err == nil) != want {
			t.Errorf("identifier %s: err = %v, want allowed=%v", identifier, err, want)
		}
	}
	if err := RequireCodeSignature(`anchor apple generic and certificate leaf[subject.OU] = "ZZZZZZZZZZ"`)(conn); err == nil {
		t.Error("other team accepted")
	}
}
