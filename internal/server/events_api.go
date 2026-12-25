package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"time"

	"vocat/internal/developer"
)

// Intervals for /api/events. Variables so tests can shorten them.
var (
	eventsCheckInterval     = time.Second
	eventsHeartbeatInterval = 25 * time.Second
)

// handleEvents streams the state the app shows everywhere, so the app does not
// have to poll for it:
//
//	event: devices  data: the same object GET /api/devices returns under "data"
//	event: sms      data: {}  (SMS rows changed; refetch what is on screen)
//	event: ping     data: {}  (every 25 s, so clients can detect a stuck stream)
//
// Both are sent once on connect, then only when they change. Device state is
// checked every second inside the daemon (memory and SQLite only, no modem
// I/O); new SMS rows are pushed immediately.
func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	if !requireMethod(w, r, http.MethodGet) {
		return
	}
	ctx := r.Context()
	controller := beginSSE(w)

	var lastDevices []byte
	sendDevices := func() error {
		limit := developer.DeviceLimit(ctx, s.store, s.developerEnabled)
		summaries := s.deviceSummaries()
		key, err := json.Marshal(map[string]any{"device_limit": limit, "devices": withoutVolatileFields(summaries)})
		if err != nil || bytes.Equal(key, lastDevices) {
			return err
		}
		lastDevices = key
		return writeSSEEvent(w, controller, "devices", map[string]any{"device_limit": limit, "devices": summaries})
	}

	lastSMS := ""
	sendSMS := func(force bool) error {
		fingerprint, err := s.store.SMSFingerprint(ctx)
		if err != nil {
			return err
		}
		if !force && fingerprint == lastSMS {
			return nil
		}
		lastSMS = fingerprint
		return writeSSEEvent(w, controller, "sms", map[string]any{})
	}

	if sendDevices() != nil || sendSMS(true) != nil {
		return
	}
	check := time.NewTicker(eventsCheckInterval)
	defer check.Stop()
	heartbeat := time.NewTicker(eventsHeartbeatInterval)
	defer heartbeat.Stop()
	inserted := s.store.SMSInserted()
	for {
		var err error
		select {
		case <-ctx.Done():
			return
		case <-inserted:
			inserted = s.store.SMSInserted()
			err = sendSMS(false)
		case <-check.C:
			if err = sendDevices(); err == nil {
				err = sendSMS(false)
			}
		case <-heartbeat.C:
			err = writeSSEEvent(w, controller, "ping", map[string]any{})
		}
		if err != nil {
			if ctx.Err() == nil {
				s.logger.Warn("event stream stopped", "error", err)
			}
			return
		}
	}
}

// withoutVolatileFields copies the summaries without fields that change on
// every read even when nothing happened: a device with no VoWiFi session gets
// an idle runtime stamped with the current time. The app does not use it.
func withoutVolatileFields(summaries []map[string]any) []map[string]any {
	result := make([]map[string]any, len(summaries))
	for index, summary := range summaries {
		runtime, ok := summary["vowifi_runtime"].(map[string]any)
		if !ok {
			result[index] = summary
			continue
		}
		copied := make(map[string]any, len(summary))
		for key, value := range summary {
			copied[key] = value
		}
		trimmed := make(map[string]any, len(runtime))
		for key, value := range runtime {
			if key != "updated_at" {
				trimmed[key] = value
			}
		}
		copied["vowifi_runtime"] = trimmed
		result[index] = copied
	}
	return result
}
