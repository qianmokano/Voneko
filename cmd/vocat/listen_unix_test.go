package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// shortTempDir returns a directory whose paths fit sockaddr_un (t.TempDir()
// on macOS lives under a long /var/folders path).
func shortTempDir(t *testing.T) string {
	t.Helper()
	directory, err := os.MkdirTemp("/tmp", "vct")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	return directory
}

func TestListenUnixIsOwnerOnly(t *testing.T) {
	runDirectory := filepath.Join(shortTempDir(t), "run")
	socketPath := filepath.Join(runDirectory, "vonekod.sock")
	listener, err := listenUnix(socketPath)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()

	socketInfo, err := os.Lstat(socketPath)
	if err != nil {
		t.Fatal(err)
	}
	if socketInfo.Mode()&os.ModeSocket == 0 || socketInfo.Mode().Perm() != 0o600 {
		t.Fatalf("socket mode = %v, want socket 0600", socketInfo.Mode())
	}
	directoryInfo, err := os.Stat(runDirectory)
	if err != nil {
		t.Fatal(err)
	}
	if directoryInfo.Mode().Perm() != 0o700 {
		t.Fatalf("run directory mode = %v, want 0700", directoryInfo.Mode().Perm())
	}
	connection, err := net.Dial("unix", socketPath)
	if err != nil {
		t.Fatalf("owner could not connect: %v", err)
	}
	_ = connection.Close()
}

func TestEnsurePrivateDirectoryTightensPermissions(t *testing.T) {
	directory := filepath.Join(shortTempDir(t), "run")
	if err := os.Mkdir(directory, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := ensurePrivateDirectory(directory); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(directory)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o700 {
		t.Fatalf("mode = %v, want 0700", info.Mode().Perm())
	}
}

func TestListenUnixReplacesStaleSocket(t *testing.T) {
	socketPath := filepath.Join(shortTempDir(t), "vonekod.sock")
	stale, err := net.Listen("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	// Leave the node behind like a crashed daemon would.
	stale.(*net.UnixListener).SetUnlinkOnClose(false)
	_ = stale.Close()

	listener, err := listenUnix(socketPath)
	if err != nil {
		t.Fatalf("stale socket was not replaced: %v", err)
	}
	_ = listener.Close()
}

func TestListenUnixRefusesLiveSocketAndNonSocket(t *testing.T) {
	directory := shortTempDir(t)
	livePath := filepath.Join(directory, "live.sock")
	live, err := net.Listen("unix", livePath)
	if err != nil {
		t.Fatal(err)
	}
	defer live.Close()
	if _, err := listenUnix(livePath); err == nil || !strings.Contains(err.Error(), "already served") {
		t.Fatalf("live socket error = %v", err)
	}

	regularPath := filepath.Join(directory, "regular")
	if err := os.WriteFile(regularPath, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := listenUnix(regularPath); err == nil || !strings.Contains(err.Error(), "not a socket") {
		t.Fatalf("regular file error = %v", err)
	}
	if content, err := os.ReadFile(regularPath); err != nil || string(content) != "keep" {
		t.Fatalf("regular file was modified: %q %v", content, err)
	}
}

func TestLockServerInstanceIsExclusive(t *testing.T) {
	runDirectory := filepath.Join(shortTempDir(t), "run")
	first, err := lockServerInstance(runDirectory)
	if err != nil {
		t.Fatal(err)
	}
	defer first.Close()
	if second, err := lockServerInstance(runDirectory); err == nil {
		_ = second.Close()
		t.Fatal("second daemon acquired the instance lock")
	}
}
