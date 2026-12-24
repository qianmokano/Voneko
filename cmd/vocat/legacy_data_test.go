package main

import (
	"context"
	"database/sql"
	"log/slog"
	"os"
	"path/filepath"
	"testing"

	"vocat/internal/config"
)

func newLegacyData(t *testing.T) (legacyDir, databasePath string) {
	t.Helper()
	root := t.TempDir()
	legacyDir = filepath.Join(root, legacyDataDirName)
	plugin := filepath.Join(legacyDir, "plugins", "demo", "bin")
	if err := os.MkdirAll(plugin, 0o750); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(plugin, "backend"), []byte("x"), 0o700); err != nil {
		t.Fatal(err)
	}
	return legacyDir, filepath.Join(root, "Voneko", "voneko.db")
}

func TestAdoptLegacyDataCopiesOnce(t *testing.T) {
	ctx := context.Background()
	legacyDir, databasePath := newLegacyData(t)
	legacy, err := sql.Open("sqlite", filepath.Join(legacyDir, legacyDatabaseName))
	if err != nil {
		t.Fatal(err)
	}
	// Left open, so the row is still only in the write-ahead log.
	defer legacy.Close()
	legacy.SetMaxOpenConns(1)
	for _, statement := range []string{
		"PRAGMA journal_mode = WAL", "PRAGMA user_version = 31",
		"CREATE TABLE sample (value TEXT)", "INSERT INTO sample VALUES ('kept')",
	} {
		if _, err := legacy.Exec(statement); err != nil {
			t.Fatal(err)
		}
	}

	lock, err := adoptLegacyData(ctx, legacyDir, databasePath, slog.Default())
	if err != nil {
		t.Fatal(err)
	}
	copied, err := sql.Open("sqlite", databasePath)
	if err != nil {
		t.Fatal(err)
	}
	defer copied.Close()
	var value string
	var version int
	if err := copied.QueryRow("SELECT value FROM sample").Scan(&value); err != nil || value != "kept" {
		t.Fatalf("value = %q, %v", value, err)
	}
	if err := copied.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 31 {
		t.Fatalf("user_version = %d, %v", version, err)
	}
	for path, mode := range map[string]os.FileMode{
		databasePath: 0o600,
		filepath.Join(filepath.Dir(databasePath), "plugins", "demo", "bin", "backend"): 0o700,
	} {
		if info, err := os.Stat(path); err != nil || info.Mode().Perm() != mode {
			t.Fatalf("%s: %v, %v", path, info, err)
		}
	}
	if _, err := os.Stat(filepath.Join(legacyDir, legacyDatabaseName)); err != nil {
		t.Fatalf("old database: %v", err)
	}

	// While the lock is held, an old daemon (or a second adoption) is refused.
	if second, err := adoptLegacyData(ctx, legacyDir, databasePath, slog.Default()); err == nil {
		_ = second.Close()
		t.Fatal("the old instance lock was not held")
	}
	_ = lock.Close()

	// Later starts keep the new database.
	if _, err := copied.Exec("UPDATE sample SET value = 'new'"); err != nil {
		t.Fatal(err)
	}
	lock, err = adoptLegacyData(ctx, legacyDir, databasePath, slog.Default())
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err := copied.QueryRow("SELECT value FROM sample").Scan(&value); err != nil || value != "new" {
		t.Fatalf("value = %q, %v", value, err)
	}
}

func TestAdoptLegacyDataWaitsForOldDaemon(t *testing.T) {
	legacyDir, databasePath := newLegacyData(t)
	lock, err := lockInstanceFile(filepath.Join(legacyDir, "run"), legacyLockName, "busy")
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if _, err := adoptLegacyData(context.Background(), legacyDir, databasePath, slog.Default()); err == nil {
		t.Fatal("adopted data while the old daemon was running")
	}
	if _, err := os.Stat(databasePath); !os.IsNotExist(err) {
		t.Fatalf("database: %v", err)
	}
}

func TestLegacyDataDirOnlyForDefaultLocation(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("VONEKO_DATA_DIR", "")
	legacyDir := filepath.Join(home, "Library", "Application Support", legacyDataDirName)
	if got := legacyDataDir(config.Default()); got != "" {
		t.Fatalf("without old data: %q", got)
	}
	if err := os.MkdirAll(legacyDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(legacyDir, legacyDatabaseName), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if got := legacyDataDir(config.Default()); got != legacyDir {
		t.Fatalf("got %q, want %q", got, legacyDir)
	}
	custom := config.Default()
	custom.DatabasePath = filepath.Join(home, "other.db")
	if got := legacyDataDir(custom); got != "" {
		t.Fatalf("custom database: %q", got)
	}
	t.Setenv("VONEKO_DATA_DIR", filepath.Join(home, "data"))
	if got := legacyDataDir(config.Default()); got != "" {
		t.Fatalf("custom data directory: %q", got)
	}
}
