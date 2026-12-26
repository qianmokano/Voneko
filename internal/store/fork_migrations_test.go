package store

import (
	"context"
	"database/sql"
	"path/filepath"
	"strconv"
	"testing"
)

// legacyForkDatabase builds a database the way Voneko 0.2.0 numbered it: the
// credential drop as 31 and upstream's 31.. one number up, ending at version.
func legacyForkDatabase(t *testing.T, version int) string {
	t.Helper()
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "legacy.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	run := func(statements []string) {
		for _, statement := range statements {
			if _, err := raw.ExecContext(ctx, statement); err != nil {
				t.Fatalf("%s: %v", statement, err)
			}
		}
	}
	for v := 1; v <= 30; v++ {
		run(migrationStatements(v))
	}
	run(forkMigrationStatements(1))
	for v := legacyForkMigration + 1; v <= version; v++ {
		run(migrationStatements(v - 1))
	}
	run([]string{
		`INSERT INTO sms_messages (device_id, direction, peer, body, message_time, created_at, updated_at)
		 VALUES ('modem', 'incoming', '10086', 'kept', 100, 100, 100)`,
		"PRAGMA user_version = " + strconv.Itoa(version),
	})
	return path
}

func schemaVersions(t *testing.T, database *Store) (upstream, fork int) {
	t.Helper()
	ctx := context.Background()
	if err := database.db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&upstream); err != nil {
		t.Fatal(err)
	}
	if err := database.db.QueryRowContext(ctx, "SELECT version FROM voneko_schema").Scan(&fork); err != nil {
		t.Fatal(err)
	}
	return upstream, fork
}

func hasTable(t *testing.T, database *Store, name string) bool {
	t.Helper()
	var count int
	if err := database.db.QueryRow(
		`SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?`, name,
	).Scan(&count); err != nil {
		t.Fatal(err)
	}
	return count > 0
}

func TestForkNumberingAdoptsLegacyDatabases(t *testing.T) {
	for _, version := range []int{31, 32, 33, 34} {
		t.Run(strconv.Itoa(version), func(t *testing.T) {
			path := legacyForkDatabase(t, version)
			database, err := Open(context.Background(), path)
			if err != nil {
				t.Fatal(err)
			}
			upstream, fork := schemaVersions(t, database)
			if upstream != schemaVersion || fork != forkSchemaVersion {
				t.Fatalf("versions = %d/%d, want %d/%d", upstream, fork, schemaVersion, forkSchemaVersion)
			}
			var body string
			if err := database.db.QueryRow(`SELECT body FROM sms_messages`).Scan(&body); err != nil || body != "kept" {
				t.Fatalf("body = %q, %v", body, err)
			}
			for _, table := range []string{"admins", "sessions", "api_tokens", "sso_bindings", "sso_flows"} {
				if hasTable(t, database, table) {
					t.Fatalf("credential table %s came back", table)
				}
			}
			for _, table := range []string{"sms_pruned_modem_records", "incoming_calls", "voice_settings"} {
				if !hasTable(t, database, table) {
					t.Fatalf("missing %s", table)
				}
			}
			// Reopening changes nothing.
			if err := database.Close(); err != nil {
				t.Fatal(err)
			}
			again := openTestStore(t, path)
			if upstream, fork := schemaVersions(t, again); upstream != schemaVersion || fork != forkSchemaVersion {
				t.Fatalf("after reopen: %d/%d", upstream, fork)
			}
		})
	}
}

func TestForkMigrationsOnUpstreamDatabase(t *testing.T) {
	// An upstream database at its latest version still has admins: it keeps its
	// number and gets the credential drop as Voneko migration 1.
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "upstream.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	for v := 1; v <= schemaVersion; v++ {
		for _, statement := range migrationStatements(v) {
			if _, err := raw.ExecContext(ctx, statement); err != nil {
				t.Fatal(err)
			}
		}
	}
	if _, err := raw.ExecContext(ctx, "PRAGMA user_version = "+strconv.Itoa(schemaVersion)); err != nil {
		t.Fatal(err)
	}
	raw.Close()

	database := openTestStore(t, path)
	if upstream, fork := schemaVersions(t, database); upstream != schemaVersion || fork != forkSchemaVersion {
		t.Fatalf("versions = %d/%d", upstream, fork)
	}
	if hasTable(t, database, "admins") {
		t.Fatal("admins survived")
	}
}

func TestForkSchemaRejectsNewerVersion(t *testing.T) {
	path := filepath.Join(t.TempDir(), "newer.db")
	database := openTestStore(t, path)
	if _, err := database.db.Exec(`UPDATE voneko_schema SET version = ?`, forkSchemaVersion+1); err != nil {
		t.Fatal(err)
	}
	database.Close()
	if _, err := Open(context.Background(), path); err == nil {
		t.Fatal("opened a database from a newer Voneko")
	}
}
