//go:build darwin

// Command voneko-netd is Voneko's privileged network helper. It runs as root
// (LaunchDaemon) and lets the console user's vonekod create utun interfaces,
// assign their addresses and add interface-scoped routes. See internal/netd.
//
// Inside the app bundle the helper serves only processes signed by its own
// team with the identifier com.thekanojyo.voneko.agent. Development installs, which are
// unsigned, name the allowed UIDs with -allow-uid instead.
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

	"vocat/internal/binwatch"
	"vocat/internal/netd"
)

// launchdLabel is the label of the LaunchDaemon that runs the helper
// (macos/launchd/bundle/com.thekanojyo.voneko.netd.plist).
const launchdLabel = "com.thekanojyo.voneko.netd"

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "voneko-netd:", err)
		os.Exit(1)
	}
}

func run() error {
	socketPath := flag.String("socket", netd.DefaultSocketPath, "helper socket path")
	allow := flag.String("allow-uid", "", "comma-separated UIDs allowed to call the helper (development installs; replaces the code-signature check)")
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
	logger := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	var authorize netd.Authorizer
	if len(allowed) > 0 {
		authorize = netd.AllowUIDs(netd.PeerCredentialUID, allowed)
		logger.Info("authorizing callers by uid", "allowed_uids", *allow)
	} else {
		team := netd.SelfTeamID()
		if team == "" {
			return fmt.Errorf("the helper is not signed with a team ID; pass -allow-uid for a development install")
		}
		requirement, err := netd.CallerRequirement(team, netd.CallerIdentifier)
		if err != nil {
			return err
		}
		authorize = netd.RequireCodeSignature(requirement)
		logger.Info("authorizing callers by code signature", "requirement", requirement)
	}
	listener, err := netd.Listen(*socketPath)
	if err != nil {
		return err
	}
	defer os.Remove(*socketPath)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	// Under launchd, exit when an update replaces this binary: KeepAlive starts
	// the new version. Serve undoes every client's routes and IPsec plans before
	// it returns, and vonekod rebuilds them once the new helper listens.
	if binwatch.LaunchdService(launchdLabel) {
		if executable, err := binwatch.Executable(); err != nil {
			logger.Warn("not watching executable for updates", "error", err)
		} else {
			go binwatch.Watch(ctx, logger, executable, binwatch.Options{}, stop)
		}
	}
	logger.Info("voneko-netd listening", "socket", *socketPath)
	server := &netd.Server{
		System:    netd.DarwinSystem{},
		Authorize: authorize,
		Logger:    logger,
	}
	return server.Serve(ctx, listener)
}
