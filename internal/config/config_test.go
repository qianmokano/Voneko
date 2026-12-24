package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var configEnvironment = []string{
	"VONEKO_CONFIG",
	"VONEKO_SOCKET",
	"VONEKO_DATA_DIR",
	"VONEKO_DATABASE_PATH",
	"VONEKO_SHUTDOWN_TIMEOUT",
	"VONEKO_MAX_REQUEST_BODY_BYTES",
	"VONEKO_MCP_ENABLED",
	"VONEKO_PROBE_UNKNOWN_USB",
}

func clearConfigEnvironment(t *testing.T) {
	t.Helper()
	for _, name := range configEnvironment {
		t.Setenv(name, "")
		if err := os.Unsetenv(name); err != nil {
			t.Fatalf("unset %s: %v", name, err)
		}
	}
}

func TestLoadDefaults(t *testing.T) {
	clearConfigEnvironment(t)

	// t.TempDir() on macOS exceeds the 104-byte sun_path limit; real home
	// directories are short.
	home, err := os.MkdirTemp("/tmp", "vh")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(home) })
	t.Setenv("HOME", home)
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load() error = %v", err)
	}
	dataDir := filepath.Join(home, "Library", "Application Support", "Voneko")
	if cfg.SocketPath != filepath.Join(dataDir, "run", "vonekod.sock") {
		t.Fatalf("SocketPath = %q", cfg.SocketPath)
	}
	if cfg.DatabasePath != filepath.Join(dataDir, "voneko.db") {
		t.Fatalf("DatabasePath = %q", cfg.DatabasePath)
	}
	if cfg.ProbeUnknownUSB {
		t.Fatal("unknown USB serial probing must be opt-in")
	}
}

func TestUnknownUSBProbingRequiresExplicitConfiguration(t *testing.T) {
	clearConfigEnvironment(t)
	path := filepath.Join(t.TempDir(), "voneko.json")
	if err := os.WriteFile(path, []byte(`{"probe_unknown_usb":true}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("VONEKO_CONFIG", path)
	if cfg, err := Load(); err != nil || !cfg.ProbeUnknownUSB {
		t.Fatalf("file opt-in: %+v %v", cfg, err)
	}
	t.Setenv("VONEKO_PROBE_UNKNOWN_USB", "false")
	if cfg, err := Load(); err != nil || cfg.ProbeUnknownUSB {
		t.Fatalf("environment override: %+v %v", cfg, err)
	}
	t.Setenv("VONEKO_PROBE_UNKNOWN_USB", "invalid")
	if _, err := Load(); err == nil {
		t.Fatal("invalid opt-in accepted")
	}
}

func TestLoadFileThenEnvironmentOverride(t *testing.T) {
	clearConfigEnvironment(t)
	path := filepath.Join(t.TempDir(), "voneko.json")
	content := []byte(`{
		"socket_path": "/tmp/from-file.sock",
		"database_path": "/tmp/from-file.db",
		"shutdown_timeout": "12s",
		"max_request_body_bytes": 4096
	}`)
	if err := os.WriteFile(path, content, 0o600); err != nil {
		t.Fatal(err)
	}

	t.Setenv("VONEKO_CONFIG", path)
	t.Setenv("VONEKO_SOCKET", "/tmp/from-env.sock")

	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load() error = %v", err)
	}
	if cfg.SocketPath != "/tmp/from-env.sock" {
		t.Fatalf("environment override not applied: %+v", cfg)
	}
	if cfg.DatabasePath != "/tmp/from-file.db" || cfg.ShutdownTimeout != 12*time.Second {
		t.Fatalf("file values not applied: %+v", cfg)
	}
}

func TestLoadRejectsUnknownJSONField(t *testing.T) {
	clearConfigEnvironment(t)
	path := filepath.Join(t.TempDir(), "voneko.json")
	if err := os.WriteFile(path, []byte(`{"unknown": true}`), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("VONEKO_CONFIG", path)

	if _, err := Load(); err == nil {
		t.Fatal("Load() unexpectedly accepted unknown field")
	}
}

func TestLoadRejectsRemovedNetworkAndCredentialKeys(t *testing.T) {
	for _, key := range []string{"address", "session_ttl", "secure_cookies", "admin_username", "admin_password"} {
		clearConfigEnvironment(t)
		path := filepath.Join(t.TempDir(), "voneko.json")
		if err := os.WriteFile(path, []byte(`{"`+key+`": "x"}`), 0o600); err != nil {
			t.Fatal(err)
		}
		t.Setenv("VONEKO_CONFIG", path)
		if _, err := Load(); err == nil {
			t.Fatalf("Load() accepted removed key %q", key)
		}
	}
}

func TestLoadRejectsUnusableSocketPath(t *testing.T) {
	for _, value := range []string{"relative/vonekod.sock", "/" + strings.Repeat("a", 120)} {
		clearConfigEnvironment(t)
		t.Setenv("VONEKO_SOCKET", value)
		if _, err := Load(); err == nil {
			t.Fatalf("Load() accepted socket path %q", value)
		}
	}
}

func TestLoadRejectsInvalidEnvironment(t *testing.T) {
	clearConfigEnvironment(t)
	t.Setenv("VONEKO_SHUTDOWN_TIMEOUT", "tomorrow")

	if _, err := Load(); err == nil {
		t.Fatal("Load() unexpectedly accepted invalid duration")
	}
}

func TestMCPEnabledEnvironmentOverride(t *testing.T) {
	clearConfigEnvironment(t)
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.MCPEnabled {
		t.Fatal("MCP is not enabled by default")
	}
	t.Setenv("VONEKO_MCP_ENABLED", "true")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.MCPEnabled {
		t.Fatal("VONEKO_MCP_ENABLED=true did not enable MCP")
	}
	t.Setenv("VONEKO_MCP_ENABLED", "false")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MCPEnabled {
		t.Fatal("VONEKO_MCP_ENABLED=false did not disable MCP")
	}
	t.Setenv("VONEKO_MCP_ENABLED", "maybe")
	if _, err := Load(); err == nil {
		t.Fatal("invalid VONEKO_MCP_ENABLED accepted")
	}
}
