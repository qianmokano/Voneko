package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"golang.org/x/sys/unix"
)

// lockServerInstance takes an exclusive, non-blocking flock in the daemon's
// private run directory. The modem USB interfaces and the socket are owned by
// exactly one daemon per user; a second `voneko serve` must fail fast instead
// of fighting over libusb interface claims.
func lockServerInstance(runDirectory string) (*os.File, error) {
	return lockInstanceFile(runDirectory, "vonekod.lock", "another voneko daemon is already running for this user")
}

func lockInstanceFile(runDirectory, name, busy string) (*os.File, error) {
	if err := ensurePrivateDirectory(runDirectory); err != nil {
		return nil, err
	}
	path := filepath.Join(runDirectory, name)
	fd, err := unix.Open(path, unix.O_CREAT|unix.O_RDWR|unix.O_CLOEXEC|unix.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open server instance lock: %w", err)
	}
	file := os.NewFile(uintptr(fd), path)
	if err := unix.Flock(fd, unix.LOCK_EX|unix.LOCK_NB); err != nil {
		_ = file.Close()
		if errors.Is(err, unix.EWOULDBLOCK) || errors.Is(err, unix.EAGAIN) {
			return nil, errors.New(busy)
		}
		return nil, fmt.Errorf("lock server instance: %w", err)
	}
	return file, nil
}
