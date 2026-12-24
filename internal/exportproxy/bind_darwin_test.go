//go:build darwin

package exportproxy

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestBoundDialerPinsToInterface(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		if connection, err := listener.Accept(); err == nil {
			_ = connection.Close()
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	dialer := boundDialer("lo0")
	connection, err := dialer.DialContext(ctx, "tcp4", listener.Addr().String())
	if err != nil {
		t.Fatalf("dial through lo0: %v", err)
	}
	_ = connection.Close()

	missing := boundDialer("utun999")
	if _, err := missing.DialContext(ctx, "tcp4", listener.Addr().String()); err == nil || !strings.Contains(err.Error(), "utun999") {
		t.Fatalf("missing interface error = %v", err)
	}
}

func TestExportRouteDNSServersReadsDataDirectory(t *testing.T) {
	dataDir := t.TempDir()
	t.Setenv("VONEKO_DATA_DIR", dataDir)
	if servers := exportRouteDNSServers("utun7"); len(servers) != 2 || servers[0] != "1.1.1.1" {
		t.Fatalf("fallback servers = %v", servers)
	}
	if err := os.MkdirAll(filepath.Join(dataDir, "run"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dataDir, "run", "cellular-utun7.dns"), []byte("10.0.0.53\nnot-an-ip\n2001:db8::53\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	servers := exportRouteDNSServers("utun7")
	if len(servers) != 2 || servers[0] != "10.0.0.53" || servers[1] != "2001:db8::53" {
		t.Fatalf("servers = %v", servers)
	}
	if servers := exportRouteDNSServers("../etc"); servers[0] != "1.1.1.1" {
		t.Fatalf("path-like interface accepted: %v", servers)
	}
}
