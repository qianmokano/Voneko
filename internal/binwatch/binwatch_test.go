package binwatch

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func fast() Options { return Options{Interval: 10 * time.Millisecond, Settle: 30 * time.Millisecond} }

func watch(t *testing.T, path string) (<-chan struct{}, context.CancelFunc) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	fired := make(chan struct{}, 1)
	done := make(chan struct{})
	go func() {
		defer close(done)
		Watch(ctx, slog.New(slog.NewTextHandler(io.Discard, nil)), path, fast(), func() { fired <- struct{}{} })
	}()
	t.Cleanup(func() { cancel(); <-done })
	return fired, cancel
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
}

func TestFiresWhenReplacedLikeAnAppUpdate(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "voneko")
	write(t, path, "old")
	fired, _ := watch(t, path)
	time.Sleep(30 * time.Millisecond)
	// Remove, then write the new file a little later, as a bundle swap does.
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	select {
	case <-fired:
		t.Fatal("fired while the executable was missing")
	case <-time.After(80 * time.Millisecond):
	}
	write(t, filepath.Join(dir, "new"), "new build")
	if err := os.Rename(filepath.Join(dir, "new"), path); err != nil {
		t.Fatal(err)
	}
	select {
	case <-fired:
	case <-time.After(2 * time.Second):
		t.Fatal("did not fire after replacement")
	}
}

func TestQuietWhileUnchanged(t *testing.T) {
	path := filepath.Join(t.TempDir(), "voneko")
	write(t, path, "same")
	fired, _ := watch(t, path)
	select {
	case <-fired:
		t.Fatal("fired without a change")
	case <-time.After(150 * time.Millisecond):
	}
}

func TestLaunchdService(t *testing.T) {
	t.Setenv("XPC_SERVICE_NAME", "com.thekanojyo.voneko.agent")
	if !LaunchdService("com.thekanojyo.voneko.agent") || LaunchdService("com.thekanojyo.voneko.netd") {
		t.Fatal("label match")
	}
	t.Setenv("XPC_SERVICE_NAME", "")
	if LaunchdService("com.thekanojyo.voneko.agent") {
		t.Fatal("matched without launchd")
	}
}
