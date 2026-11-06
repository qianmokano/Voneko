package server

import (
	"context"
	"log/slog"
	"net"
	"net/http"
	"strings"
	"time"

	"vocat/internal/store"
)

// recordAudit writes one security-relevant event to the audit trail. Failures
// are logged but never block the request being audited.
func (s *Server) recordAudit(
	ctx context.Context,
	actor string,
	action string,
	entityType string,
	entityID string,
	outcome string,
	remoteAddr string,
) {
	level := slog.LevelInfo
	if !strings.EqualFold(strings.TrimSpace(outcome), "success") {
		level = slog.LevelWarn
	}
	if s.logger != nil {
		s.logger.Log(ctx, level, "user operation",
			"category", auditLogCategory(action),
			"event", action,
			"actor", actor,
			"entity_type", entityType,
			"entity_id", entityID,
			"outcome", outcome,
		)
	}
	if s.store == nil {
		return
	}
	_, err := s.store.AppendAuditEvent(ctx, store.AuditEvent{
		Actor:      actor,
		Action:     action,
		EntityType: entityType,
		EntityID:   entityID,
		Outcome:    outcome,
		RemoteAddr: remoteAddr,
		CreatedAt:  time.Now().UTC(),
	})
	if err != nil {
		s.logger.Warn("write audit event failed", "category", "system", "action", action, "raw_error", err)
	}
}

func auditLogCategory(action string) string {
	action = strings.ToLower(strings.TrimSpace(action))
	switch {
	case strings.Contains(action, ".sms") || strings.HasPrefix(action, "sms."):
		return "sms"
	case strings.Contains(action, ".call") || strings.HasPrefix(action, "call."):
		return "call"
	case strings.Contains(action, "vowifi") || strings.Contains(action, "ims"):
		return "vowifi"
	case strings.Contains(action, "device") || strings.Contains(action, "esim") ||
		strings.Contains(action, ".at.") || strings.Contains(action, ".ussd"):
		return "hardware"
	default:
		return "operation"
	}
}

// localActor is the audit actor for every request on the owner-only Unix
// socket. MCP tools record "mcp" and the Telegram bot "telegram:<id>".
const localActor = "local"

// audit records an API-initiated event. Every peer on the Unix socket is the
// local console user, so the actor is fixed.
func (s *Server) audit(r *http.Request, action string, entityType string, entityID string, outcome string) {
	s.recordAudit(r.Context(), localActor, action, entityType, entityID, outcome, requestRemoteHost(r))
}

func requestRemoteHost(r *http.Request) string {
	host, _, err := net.SplitHostPort(strings.TrimSpace(r.RemoteAddr))
	if err != nil {
		return strings.TrimSpace(r.RemoteAddr)
	}
	return host
}
