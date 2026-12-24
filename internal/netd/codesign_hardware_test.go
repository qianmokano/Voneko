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
// signed by a real team, e.g. codesign -s "Apple Development: …" -i com.thekanojyo.voneko.agent:
//
//	VONEKO_SIGNED_CLIENT=/tmp/client VONEKO_TEAM=ABCDE12345 go test -tags hardware -run SignedClient ./internal/netd
func TestRequireCodeSignatureAcceptsSignedClient(t *testing.T) {
	client, team := os.Getenv("VONEKO_SIGNED_CLIENT"), os.Getenv("VONEKO_TEAM")
	if client == "" || team == "" {
		t.Skip("VONEKO_SIGNED_CLIENT and VONEKO_TEAM not set")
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
	for identifier, want := range map[string]bool{CallerIdentifier: true, "com.thekanojyo.voneko.other": false} {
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
