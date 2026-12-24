// Package binwatch notices when the running executable is replaced on disk,
// e.g. by an app update, so a launchd job can exit and be restarted on the
// new binary. Without that, the old process keeps running code that no
// longer matches the signed file at its path, and voneko-netd's code-signature
// check rejects it.
package binwatch

import (
	"context"
	"log/slog"
	"os"
	"path/filepath"
	"time"
)

// LaunchdService reports whether this process is the launchd job label.
// launchd sets XPC_SERVICE_NAME for its jobs; a process started by hand has
// no one to restart it, so it must not exit on its own.
func LaunchdService(label string) bool {
	return os.Getenv("XPC_SERVICE_NAME") == label
}

type fileID struct {
	device, inode uint64
	size          int64
	modified      time.Time
}

// Options tune Watch; zero values use the defaults.
type Options struct {
	// Interval between checks. Default 15s.
	Interval time.Duration
	// Settle is how long the new file must stay unchanged before onReplaced
	// runs, so a copy in progress isn't launched half-written. Default 3s.
	Settle time.Duration
}

// Watch checks path until ctx ends. When the file there is replaced or
// modified, and the new one has settled, it calls onReplaced once and
// returns. A missing file (mid-update) is waited out.
func Watch(ctx context.Context, logger *slog.Logger, path string, options Options, onReplaced func()) {
	if options.Interval <= 0 {
		options.Interval = 15 * time.Second
	}
	if options.Settle <= 0 {
		options.Settle = 3 * time.Second
	}
	original, err := identify(path)
	if err != nil {
		logger.Warn("not watching executable for updates", "path", path, "error", err)
		return
	}
	ticker := time.NewTicker(options.Interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		current, err := identify(path)
		if err == nil && current == original {
			continue
		}
		if !settle(ctx, path, options.Settle) {
			continue
		}
		logger.Info("executable replaced; restarting to run the new version", "path", path)
		onReplaced()
		return
	}
}

// settle waits until path exists and is unchanged for the settle period.
func settle(ctx context.Context, path string, period time.Duration) bool {
	previous, err := identify(path)
	for {
		select {
		case <-ctx.Done():
			return false
		case <-time.After(period):
		}
		current, currentErr := identify(path)
		if err == nil && currentErr == nil && current == previous {
			return true
		}
		previous, err = current, currentErr
	}
}

// Executable returns this process's executable path with symlinks resolved.
func Executable() (string, error) {
	path, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.EvalSymlinks(path)
}
