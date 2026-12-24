package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"strings"

	"vocat/internal/config"
)

// Before the project was renamed to Voneko, its data lived in these places.
const (
	legacyDataDirName  = "VoCat"
	legacyDatabaseName = "vocat.db"
	legacyLockName     = "vocatd.lock"
)

// legacyDataDir returns the pre-rename data directory next to the default one,
// or "" when the daemon was pointed at another location or there is no old
// database.
func legacyDataDir(cfg config.Config) string {
	if strings.TrimSpace(os.Getenv("VONEKO_DATA_DIR")) != "" || cfg.DatabasePath != config.Default().DatabasePath {
		return ""
	}
	directory := filepath.Join(filepath.Dir(config.DataDir()), legacyDataDirName)
	if info, err := os.Stat(filepath.Join(directory, legacyDatabaseName)); err != nil || !info.Mode().IsRegular() {
		return ""
	}
	return directory
}

// adoptLegacyData copies the pre-rename data on the first start and takes the
// old daemon's instance lock. The caller keeps the returned file open for as
// long as it runs: both daemons would otherwise fight over the same modem.
// The old data is left in place.
func adoptLegacyData(ctx context.Context, legacyDir, databasePath string, logger *slog.Logger) (*os.File, error) {
	lock, err := lockInstanceFile(filepath.Join(legacyDir, "run"), legacyLockName,
		"the old VoCat service is still running; turn it off in VoCat's settings (Background Services) and quit VoCat")
	if err != nil {
		return nil, err
	}
	if _, err := os.Lstat(databasePath); err == nil {
		return lock, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		_ = lock.Close()
		return nil, fmt.Errorf("stat database: %w", err)
	}
	if err := copyLegacyData(ctx, legacyDir, databasePath); err != nil {
		_ = lock.Close()
		return nil, fmt.Errorf("copy data from %s: %w", legacyDir, err)
	}
	logger.Info("copied data from the VoCat directory", "from", legacyDir, "to", filepath.Dir(databasePath))
	return lock, nil
}

// copyLegacyData puts the database in place last, so an interrupted copy runs
// again on the next start.
func copyLegacyData(ctx context.Context, legacyDir, databasePath string) error {
	dataDir := filepath.Dir(databasePath)
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	entries, err := os.ReadDir(legacyDir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		// The run directory holds only sockets, locks and other live state.
		if entry.Name() == "run" || strings.HasPrefix(entry.Name(), legacyDatabaseName) {
			continue
		}
		target := filepath.Join(dataDir, entry.Name())
		if _, err := os.Lstat(target); err == nil {
			continue
		}
		partial := target + ".partial"
		if err := os.RemoveAll(partial); err != nil {
			return err
		}
		if err := copyTree(filepath.Join(legacyDir, entry.Name()), partial); err != nil {
			return err
		}
		if err := os.Rename(partial, target); err != nil {
			return err
		}
	}

	partial := databasePath + ".partial"
	if err := os.RemoveAll(partial); err != nil {
		return err
	}
	// VACUUM INTO also picks up changes that are still in the write-ahead log.
	database, err := sql.Open("sqlite", filepath.Join(legacyDir, legacyDatabaseName))
	if err != nil {
		return err
	}
	_, err = database.ExecContext(ctx, "VACUUM INTO ?", partial)
	if err = errors.Join(err, database.Close()); err != nil {
		return err
	}
	if err := os.Chmod(partial, 0o600); err != nil {
		return err
	}
	return os.Rename(partial, databasePath)
}

// copyTree copies files, directories and symlinks with their permissions.
func copyTree(source, target string) error {
	return filepath.WalkDir(source, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(source, path)
		if err != nil {
			return err
		}
		destination := filepath.Join(target, relative)
		info, err := entry.Info()
		if err != nil {
			return err
		}
		switch {
		case info.IsDir():
			return os.MkdirAll(destination, info.Mode().Perm()|0o700)
		case info.Mode()&os.ModeSymlink != 0:
			link, err := os.Readlink(path)
			if err != nil {
				return err
			}
			return os.Symlink(link, destination)
		case info.Mode().IsRegular():
			return copyFile(path, destination, info.Mode().Perm())
		default:
			return nil
		}
	})
}

func copyFile(source, target string, mode fs.FileMode) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	_, err = io.Copy(output, input)
	return errors.Join(err, output.Close())
}
