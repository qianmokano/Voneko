package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const maxConfigBytes = 1 << 20

// maxSocketPathBytes is sizeof(sockaddr_un.sun_path) on macOS (104) minus the
// terminating NUL byte.
const maxSocketPathBytes = 103

// Config contains the process-level settings shared by the HTTP and storage
// layers. Environment variables override values loaded from VONEKO_CONFIG.
type Config struct {
	// SocketPath is the owner-only Unix socket the daemon serves the JSON API,
	// SSE streams and MCP on. There is no TCP listener and no login layer.
	SocketPath          string
	DatabasePath        string
	ShutdownTimeout     time.Duration
	MaxRequestBodyBytes int64
	MCPEnabled          bool
	ProbeUnknownUSB     bool
}

type fileConfig struct {
	SocketPath          *string `json:"socket_path"`
	DatabasePath        *string `json:"database_path"`
	ShutdownTimeout     *string `json:"shutdown_timeout"`
	MaxRequestBodyBytes *int64  `json:"max_request_body_bytes"`
	MCPEnabled          *bool   `json:"mcp_enabled"`
	ProbeUnknownUSB     *bool   `json:"probe_unknown_usb"`
}

// DataDir is the per-user application data directory
// (~/Library/Application Support/Voneko). VONEKO_DATA_DIR overrides it.
func DataDir() string {
	if value := strings.TrimSpace(os.Getenv("VONEKO_DATA_DIR")); value != "" {
		return value
	}
	home, err := os.UserHomeDir()
	if err != nil || strings.TrimSpace(home) == "" {
		return filepath.Join(".", "data")
	}
	return filepath.Join(home, "Library", "Application Support", "Voneko")
}

// DefaultSocketPath is where the daemon listens and where `voneko mcp` and the
// app connect unless VONEKO_SOCKET overrides it.
func DefaultSocketPath() string {
	return filepath.Join(DataDir(), "run", "vonekod.sock")
}

// SocketPathFromEnvironment resolves the socket path for clients (the app and
// `voneko mcp`) without loading the full daemon configuration.
func SocketPathFromEnvironment() string {
	if value := strings.TrimSpace(os.Getenv("VONEKO_SOCKET")); value != "" {
		return value
	}
	return DefaultSocketPath()
}

// Default returns the process configuration used when no overrides are set.
func Default() Config {
	dataDir := DataDir()
	return Config{
		SocketPath:          filepath.Join(dataDir, "run", "vonekod.sock"),
		DatabasePath:        filepath.Join(dataDir, "voneko.db"),
		ShutdownTimeout:     10 * time.Second,
		MaxRequestBodyBytes: 1 << 20,
		// MCP is served on the same owner-only socket; VONEKO_MCP_ENABLED=false
		// removes the endpoints.
		MCPEnabled: true,
	}
}

// Load reads an optional strict JSON file selected by VONEKO_CONFIG and then
// applies VONEKO_* environment overrides.
func Load() (Config, error) {
	cfg := Default()

	if path := strings.TrimSpace(os.Getenv("VONEKO_CONFIG")); path != "" {
		fileValues, err := loadFile(path)
		if err != nil {
			return Config{}, err
		}
		if err := applyFile(&cfg, fileValues); err != nil {
			return Config{}, fmt.Errorf("load config %q: %w", path, err)
		}
	}

	if err := applyEnvironment(&cfg); err != nil {
		return Config{}, err
	}
	if err := cfg.Validate(); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

func loadFile(path string) (fileConfig, error) {
	file, err := os.Open(path)
	if err != nil {
		return fileConfig{}, fmt.Errorf("open config %q: %w", path, err)
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return fileConfig{}, fmt.Errorf("stat config %q: %w", path, err)
	}
	if info.Size() > maxConfigBytes {
		return fileConfig{}, fmt.Errorf("config %q exceeds %d bytes", path, maxConfigBytes)
	}

	decoder := json.NewDecoder(io.LimitReader(file, maxConfigBytes))
	decoder.DisallowUnknownFields()

	var values fileConfig
	if err := decoder.Decode(&values); err != nil {
		return fileConfig{}, fmt.Errorf("decode config %q: %w", path, err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		if err == nil {
			err = errors.New("multiple JSON values")
		}
		return fileConfig{}, fmt.Errorf("decode config %q: %w", path, err)
	}
	return values, nil
}

func applyFile(cfg *Config, values fileConfig) error {
	if values.SocketPath != nil {
		cfg.SocketPath = *values.SocketPath
	}
	if values.DatabasePath != nil {
		cfg.DatabasePath = *values.DatabasePath
	}
	if values.ShutdownTimeout != nil {
		duration, err := time.ParseDuration(*values.ShutdownTimeout)
		if err != nil {
			return fmt.Errorf("shutdown_timeout: %w", err)
		}
		cfg.ShutdownTimeout = duration
	}
	if values.MaxRequestBodyBytes != nil {
		cfg.MaxRequestBodyBytes = *values.MaxRequestBodyBytes
	}
	if values.MCPEnabled != nil {
		cfg.MCPEnabled = *values.MCPEnabled
	}
	if values.ProbeUnknownUSB != nil {
		cfg.ProbeUnknownUSB = *values.ProbeUnknownUSB
	}
	return nil
}

func applyEnvironment(cfg *Config) error {
	applyString := func(name string, target *string) {
		if value, ok := os.LookupEnv(name); ok {
			*target = value
		}
	}

	applyString("VONEKO_SOCKET", &cfg.SocketPath)
	applyString("VONEKO_DATABASE_PATH", &cfg.DatabasePath)

	if value, ok := os.LookupEnv("VONEKO_SHUTDOWN_TIMEOUT"); ok {
		duration, err := time.ParseDuration(value)
		if err != nil {
			return fmt.Errorf("VONEKO_SHUTDOWN_TIMEOUT: %w", err)
		}
		cfg.ShutdownTimeout = duration
	}
	if value, ok := os.LookupEnv("VONEKO_MAX_REQUEST_BODY_BYTES"); ok {
		size, err := strconv.ParseInt(value, 10, 64)
		if err != nil {
			return fmt.Errorf("VONEKO_MAX_REQUEST_BODY_BYTES: %w", err)
		}
		cfg.MaxRequestBodyBytes = size
	}
	if value, ok := os.LookupEnv("VONEKO_MCP_ENABLED"); ok {
		enabled, err := strconv.ParseBool(value)
		if err != nil {
			return fmt.Errorf("VONEKO_MCP_ENABLED: %w", err)
		}
		cfg.MCPEnabled = enabled
	}
	if value, ok := os.LookupEnv("VONEKO_PROBE_UNKNOWN_USB"); ok {
		enabled, err := strconv.ParseBool(value)
		if err != nil {
			return fmt.Errorf("VONEKO_PROBE_UNKNOWN_USB: %w", err)
		}
		cfg.ProbeUnknownUSB = enabled
	}
	return nil
}

// Validate rejects settings that would make the server unusable or weaken its
// basic request limits.
func (cfg Config) Validate() error {
	socketPath := strings.TrimSpace(cfg.SocketPath)
	if socketPath == "" {
		return errors.New("socket_path must not be empty")
	}
	if !filepath.IsAbs(socketPath) {
		return fmt.Errorf("socket_path %q must be absolute", socketPath)
	}
	if len(socketPath) > maxSocketPathBytes {
		return fmt.Errorf("socket_path is %d bytes; Unix sockets allow at most %d", len(socketPath), maxSocketPathBytes)
	}
	if strings.TrimSpace(cfg.DatabasePath) == "" {
		return errors.New("database_path must not be empty")
	}
	if cfg.ShutdownTimeout <= 0 || cfg.ShutdownTimeout > 5*time.Minute {
		return errors.New("shutdown_timeout must be between 1ns and 5m")
	}
	if cfg.MaxRequestBodyBytes < 1024 || cfg.MaxRequestBodyBytes > 10<<20 {
		return errors.New("max_request_body_bytes must be between 1024 and 10485760")
	}
	return nil
}
