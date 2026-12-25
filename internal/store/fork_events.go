package store

import (
	"context"
	"fmt"
)

// SMSFingerprint summarises the SMS table cheaply so a watcher can tell that
// rows were inserted, updated (read state, delivery state) or deleted without
// reading them. Two calls return the same value only when nothing a client
// displays has changed, apart from repeated edits to one row within a second.
func (s *Store) SMSFingerprint(ctx context.Context) (string, error) {
	var count, maxID int64
	var updated, read float64
	err := s.db.QueryRowContext(ctx, `SELECT COUNT(*), COALESCE(MAX(id), 0),
		TOTAL(updated_at), TOTAL(is_read) FROM sms_messages`).Scan(&count, &maxID, &updated, &read)
	if err != nil {
		return "", fmt.Errorf("read SMS fingerprint: %w", err)
	}
	return fmt.Sprintf("%d:%d:%.0f:%.0f", count, maxID, updated, read), nil
}
