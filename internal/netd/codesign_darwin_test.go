//go:build darwin

package netd

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCallerRequirementValidatesInputs(t *testing.T) {
	requirement, err := CallerRequirement("ABCDE12345", CallerIdentifier)
	if err != nil {
		t.Fatal(err)
	}
	want := `identifier "com.thekanojyo.voneko.agent" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345"`
	if requirement != want {
		t.Fatalf("requirement = %s", requirement)
	}
	for _, team := range []string{"", "abc", `ABCDE1234"`, "ABCDE12345 or always"} {
		if _, err := CallerRequirement(team, CallerIdentifier); err == nil {
			t.Fatalf("team %q accepted", team)
		}
	}
	if _, err := CallerRequirement("ABCDE12345", `x" or always`); err == nil {
		t.Fatal("identifier with a quote accepted")
	}
}

// The test binary is ad-hoc signed by the linker: it satisfies "always" but
// not a team requirement, which exercises both outcomes on a real socket.
func TestRequireCodeSignatureChecksConnectedProcess(t *testing.T) {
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
	client, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	server, err := listener.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()

	if err := RequireCodeSignature("always")(server); err != nil {
		t.Fatalf("always: %v", err)
	}
	requirement, _ := CallerRequirement("ABCDE12345", CallerIdentifier)
	err = RequireCodeSignature(requirement)(server)
	if err == nil || !strings.Contains(err.Error(), "rejected") {
		t.Fatalf("team requirement: %v", err)
	}
	if team := SelfTeamID(); team != "" {
		t.Fatalf("ad-hoc test binary reported team %q", team)
	}
}
