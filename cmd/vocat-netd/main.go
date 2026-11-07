//go:build darwin

// Command vocat-netd is VoCat's privileged network helper. It runs as root
// (LaunchDaemon) and lets the console user's vocatd create utun interfaces,
// assign their addresses and add interface-scoped routes. See internal/netd.
package main

import (
	"context"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"

	"vocat/internal/netd"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "vocat-netd:", err)
		os.Exit(1)
	}
}

func run() error {
	socketPath := flag.String("socket", netd.DefaultSocketPath, "helper socket path")
	allow := flag.String("allow-uid", "", "comma-separated UIDs allowed to call the helper")
	flag.Parse()
	if os.Geteuid() != 0 {
		return fmt.Errorf("must run as root")
	}
	allowed := map[uint32]bool{}
	for _, field := range strings.Split(*allow, ",") {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		uid, err := strconv.ParseUint(field, 10, 32)
		if err != nil || uid == 0 {
			return fmt.Errorf("invalid -allow-uid entry %q", field)
		}
		allowed[uint32(uid)] = true
	}
	if len(allowed) == 0 {
		return fmt.Errorf("-allow-uid is required")
	}
	logger := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	listener, err := netd.Listen(*socketPath)
	if err != nil {
		return err
	}
	defer os.Remove(*socketPath)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	logger.Info("vocat-netd listening", "socket", *socketPath, "allowed_uids", *allow)
	server := &netd.Server{
		System:      netd.DarwinSystem{},
		AllowedUIDs: allowed,
		PeerUID:     netd.PeerCredentialUID,
		Logger:      logger,
	}
	return server.Serve(ctx, listener)
}
