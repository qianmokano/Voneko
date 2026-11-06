package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// ensurePrivateDirectory creates directory (and parents) and requires it to
// be a real directory owned by this user with mode 0700. The API socket and
// the instance lock live there; a group/other-accessible or foreign-owned
// directory would let another account replace the socket.
func ensurePrivateDirectory(directory string) error {
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return fmt.Errorf("create %s: %w", directory, err)
	}
	info, err := os.Lstat(directory)
	if err != nil {
		return fmt.Errorf("stat %s: %w", directory, err)
	}
	if !info.IsDir() {
		return fmt.Errorf("%s is not a directory", directory)
	}
	if stat, ok := info.Sys().(*syscall.Stat_t); ok && int(stat.Uid) != os.Geteuid() {
		return fmt.Errorf("%s is owned by uid %d, not the current user", directory, stat.Uid)
	}
	if info.Mode().Perm() != 0o700 {
		if err := os.Chmod(directory, 0o700); err != nil {
			return fmt.Errorf("restrict %s to 0700: %w", directory, err)
		}
	}
	return nil
}

// listenUnix serves the API on an owner-only Unix socket. This replaces the
// former TCP listener and its login/CSRF layer: the kernel only lets the
// owning user (and root) connect, so no network peer, browser page or other
// local account can reach the API.
func listenUnix(socketPath string) (net.Listener, error) {
	if err := ensurePrivateDirectory(filepath.Dir(socketPath)); err != nil {
		return nil, err
	}
	if err := removeStaleSocket(socketPath); err != nil {
		return nil, err
	}
	// Create the socket node as 0600 from the start; there is no window in
	// which it is reachable with wider permissions.
	previous := syscall.Umask(0o177)
	listener, err := net.Listen("unix", socketPath)
	syscall.Umask(previous)
	if err != nil {
		return nil, fmt.Errorf("listen on %s: %w", socketPath, err)
	}
	if err := os.Chmod(socketPath, 0o600); err != nil {
		_ = listener.Close()
		return nil, fmt.Errorf("restrict %s to 0600: %w", socketPath, err)
	}
	return listener, nil
}

// removeStaleSocket deletes a socket left behind by a crashed daemon. The
// instance lock is already held, so a socket that still accepts connections
// belongs to a process outside our control and is refused rather than
// removed. Anything that is not a socket is never deleted.
func removeStaleSocket(socketPath string) error {
	info, err := os.Lstat(socketPath)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("stat %s: %w", socketPath, err)
	}
	if info.Mode()&os.ModeSocket == 0 {
		return fmt.Errorf("%s exists and is not a socket", socketPath)
	}
	if conn, dialErr := net.DialTimeout("unix", socketPath, 200*time.Millisecond); dialErr == nil {
		_ = conn.Close()
		return fmt.Errorf("%s is already served by another process", socketPath)
	}
	if err := os.Remove(socketPath); err != nil {
		return fmt.Errorf("remove stale socket %s: %w", socketPath, err)
	}
	return nil
}
