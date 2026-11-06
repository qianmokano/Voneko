package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

const schemaVersion = 31

var ErrNotFound = errors.New("store: not found")

// Store owns the SQLite connection used by the process.
type Store struct {
	db           *sql.DB
	logMu        sync.Mutex
	logClearedAt time.Time
	logMinLevel  string

	startupSMSID  int64 // see StartupSMSMessageID
	smsInsertedMu sync.Mutex
	smsInserted   chan struct{} // see SMSInserted
}

// Open creates the parent directory, opens SQLite, applies safety pragmas and
// runs the built-in schema migration.
func Open(ctx context.Context, path string) (*Store, error) {
	if err := prepareDatabasePath(path); err != nil {
		return nil, err
	}

	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, fmt.Errorf("open sqlite: %w", err)
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)

	closeOnError := func(err error) (*Store, error) {
		_ = db.Close()
		return nil, err
	}

	if err := db.PingContext(ctx); err != nil {
		return closeOnError(fmt.Errorf("ping sqlite: %w", err))
	}
	for _, pragma := range []string{
		"PRAGMA foreign_keys = ON",
		"PRAGMA busy_timeout = 5000",
		"PRAGMA journal_mode = WAL",
	} {
		if _, err := db.ExecContext(ctx, pragma); err != nil {
			return closeOnError(fmt.Errorf("%s: %w", pragma, err))
		}
	}
	if err := migrate(ctx, db); err != nil {
		return closeOnError(err)
	}
	if isFilesystemPath(path) {
		if err := os.Chmod(path, 0o600); err != nil {
			return closeOnError(fmt.Errorf("secure sqlite file: %w", err))
		}
	}
	s := &Store{db: db}
	// Captured before this process can save an SMS; see StartupSMSMessageID.
	if s.startupSMSID, err = s.LatestSMSMessageID(ctx); err != nil {
		return closeOnError(err)
	}
	return s, nil
}

func prepareDatabasePath(path string) error {
	if !isFilesystemPath(path) {
		return nil
	}
	parent := filepath.Dir(path)
	if parent == "." {
		return nil
	}
	if err := os.MkdirAll(parent, 0o750); err != nil {
		return fmt.Errorf("create sqlite directory: %w", err)
	}
	return nil
}

func isFilesystemPath(path string) bool {
	return path != ":memory:" && !strings.HasPrefix(path, "file:")
}

// migrate applies supported schema upgrades transactionally and rejects databases created by newer binaries.
func migrate(ctx context.Context, db *sql.DB) error {
	var version int
	if err := db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return fmt.Errorf("read sqlite schema version: %w", err)
	}
	if version > schemaVersion {
		return fmt.Errorf("sqlite schema version %d is newer than supported version %d", version, schemaVersion)
	}
	if version == schemaVersion {
		return nil
	}

	for nextVersion := version + 1; nextVersion <= schemaVersion; nextVersion++ {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin sqlite migration %d: %w", nextVersion, err)
		}
		for _, statement := range migrationStatements(nextVersion) {
			if _, err := tx.ExecContext(ctx, statement); err != nil {
				// A database whose user_version was repaired or rolled back may
				// already contain an additive column. Remaining statements in the
				// migration are still safe and must be applied.
				duplicateAdditiveColumn := (nextVersion == 7 && strings.Contains(statement, "ADD COLUMN modem_imei")) ||
					(nextVersion == 8 && strings.Contains(statement, "ADD COLUMN device_type")) ||
					(nextVersion == 14 && strings.Contains(statement, "ADD COLUMN")) ||
					(nextVersion == 16 && strings.Contains(statement, "ADD COLUMN sim_pin")) ||
					(nextVersion == 19 && strings.Contains(statement, "ADD COLUMN")) ||
					(nextVersion == 23 && strings.Contains(statement, "ADD COLUMN")) ||
					(nextVersion == 24 && strings.Contains(statement, "ADD COLUMN mbn_profile")) ||
					(nextVersion == 26 && strings.Contains(statement, "ADD COLUMN revert_profile")) ||
					(nextVersion == 29 && strings.Contains(statement, "ADD COLUMN")) ||
					(nextVersion == 30 && strings.Contains(statement, "ADD COLUMN"))
				if duplicateAdditiveColumn && strings.Contains(strings.ToLower(err.Error()), "duplicate column name") {
					continue
				}
				// Migrations 29/30 alter the credential tables that migration 31
				// drops. A database whose user_version was rolled back after 31
				// no longer has them; 31 re-runs and removes whatever was recreated.
				if (nextVersion == 29 || nextVersion == 30) &&
					strings.Contains(strings.ToLower(err.Error()), "no such table") {
					continue
				}
				_ = tx.Rollback()
				return fmt.Errorf("apply sqlite migration %d: %w", nextVersion, err)
			}
		}
		if _, err := tx.ExecContext(
			ctx,
			fmt.Sprintf("PRAGMA user_version = %d", nextVersion),
		); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("record sqlite migration %d: %w", nextVersion, err)
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("commit sqlite migration %d: %w", nextVersion, err)
		}
	}
	return nil
}

func (s *Store) Close() error {
	return s.db.Close()
}

func (s *Store) Ready(ctx context.Context) error {
	if err := s.db.PingContext(ctx); err != nil {
		return err
	}
	var one int
	if err := s.db.QueryRowContext(ctx, "SELECT 1").Scan(&one); err != nil {
		return err
	}
	if one != 1 {
		return errors.New("sqlite readiness query returned an unexpected value")
	}
	return nil
}

type rowScanner interface {
	Scan(dest ...any) error
}
