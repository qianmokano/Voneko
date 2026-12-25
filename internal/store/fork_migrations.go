package store

import (
	"context"
	"database/sql"
	"fmt"
)

// Voneko's own schema changes are numbered apart from upstream VoCat's.
// PRAGMA user_version tracks upstream's migrations (migrations.go, kept
// identical to upstream so syncs merge cleanly); voneko_schema tracks these,
// which always run after upstream's.
//
// To add one: append a case to forkMigrationStatements and bump
// forkSchemaVersion. Never renumber or edit a released case.
const forkSchemaVersion = 1

func forkMigrationStatements(version int) []string {
	switch version {
	case 1:
		// The macOS app has no login layer: the daemon is reachable only through
		// a 0600 Unix socket owned by the console user. Remove every stored
		// credential (password hash, sessions, API tokens, SSO bindings/flows).
		return []string{
			`DROP TRIGGER IF EXISTS sessions_sso_insert_guard`,
			`DROP TRIGGER IF EXISTS sessions_sso_update_guard`,
			`DROP TABLE IF EXISTS sessions`,
			`DROP TABLE IF EXISTS sso_flows`,
			`DROP TABLE IF EXISTS sso_bindings`,
			`DROP TABLE IF EXISTS api_tokens`,
			`DROP TABLE IF EXISTS admins`,
		}
	default:
		return nil
	}
}

// legacyForkMigration is the user_version that Voneko releases up to 0.2.0
// gave their credential drop, which shifted every later upstream migration
// one number up.
const legacyForkMigration = 31

func migrateAll(ctx context.Context, db *sql.DB) error {
	if err := adoptForkNumbering(ctx, db); err != nil {
		return err
	}
	if err := migrate(ctx, db); err != nil {
		return err
	}
	return migrateFork(ctx, db)
}

// adoptForkNumbering creates voneko_schema on its first run. A database from a
// release that numbered the credential drop 31 has user_version 31-34 and no
// admins table: its upstream version is one lower and its fork version is 1.
// An upstream database at 31 or above still has admins and keeps its number.
func adoptForkNumbering(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin voneko schema adoption: %w", err)
	}
	defer tx.Rollback()
	tracked, err := tableExists(ctx, tx, "voneko_schema")
	if err != nil || tracked {
		return err
	}
	var version int
	if err := tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return fmt.Errorf("read sqlite schema version: %w", err)
	}
	hasAdmins, err := tableExists(ctx, tx, "admins")
	if err != nil {
		return err
	}
	forkVersion := 0
	if version >= legacyForkMigration && !hasAdmins {
		forkVersion = 1
		if _, err := tx.ExecContext(ctx, fmt.Sprintf("PRAGMA user_version = %d", version-1)); err != nil {
			return fmt.Errorf("renumber sqlite schema version %d: %w", version, err)
		}
	}
	for _, statement := range []string{
		`CREATE TABLE voneko_schema (
			id INTEGER PRIMARY KEY CHECK (id = 1),
			version INTEGER NOT NULL CHECK (version >= 0)
		)`,
		fmt.Sprintf(`INSERT INTO voneko_schema (id, version) VALUES (1, %d)`, forkVersion),
	} {
		if _, err := tx.ExecContext(ctx, statement); err != nil {
			return fmt.Errorf("create voneko schema table: %w", err)
		}
	}
	return tx.Commit()
}

func migrateFork(ctx context.Context, db *sql.DB) error {
	var version int
	if err := db.QueryRowContext(ctx, `SELECT version FROM voneko_schema WHERE id = 1`).Scan(&version); err != nil {
		return fmt.Errorf("read voneko schema version: %w", err)
	}
	if version > forkSchemaVersion {
		return fmt.Errorf("voneko schema version %d is newer than supported version %d", version, forkSchemaVersion)
	}
	for next := version + 1; next <= forkSchemaVersion; next++ {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin voneko migration %d: %w", next, err)
		}
		for _, statement := range forkMigrationStatements(next) {
			if _, err := tx.ExecContext(ctx, statement); err != nil {
				_ = tx.Rollback()
				return fmt.Errorf("apply voneko migration %d: %w", next, err)
			}
		}
		if _, err := tx.ExecContext(ctx, `UPDATE voneko_schema SET version = ? WHERE id = 1`, next); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("record voneko migration %d: %w", next, err)
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("commit voneko migration %d: %w", next, err)
		}
	}
	return nil
}

func tableExists(ctx context.Context, tx *sql.Tx, name string) (bool, error) {
	var count int
	if err := tx.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?`, name,
	).Scan(&count); err != nil {
		return false, fmt.Errorf("look up table %s: %w", name, err)
	}
	return count > 0, nil
}
