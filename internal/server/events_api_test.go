package server

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"vocat/internal/store"
)

type sseEvent struct {
	name string
	data string
}

func readSSEEvents(t *testing.T, reader *bufio.Reader, out chan<- sseEvent) {
	t.Helper()
	go func() {
		defer close(out)
		var event sseEvent
		for {
			line, err := reader.ReadString('\n')
			if err != nil {
				return
			}
			line = strings.TrimRight(line, "\n")
			switch {
			case strings.HasPrefix(line, "event: "):
				event.name = strings.TrimPrefix(line, "event: ")
			case strings.HasPrefix(line, "data: "):
				event.data = strings.TrimPrefix(line, "data: ")
			case line == "" && event.name != "":
				out <- event
				event = sseEvent{}
			}
		}
	}()
}

func nextEvent(t *testing.T, events <-chan sseEvent, timeout time.Duration) (sseEvent, bool) {
	t.Helper()
	select {
	case event, ok := <-events:
		if !ok {
			t.Fatal("event stream closed")
		}
		return event, true
	case <-time.After(timeout):
		return sseEvent{}, false
	}
}

func TestEventStreamPushesOnlyChanges(t *testing.T) {
	previous := eventsCheckInterval
	eventsCheckInterval = 20 * time.Millisecond
	t.Cleanup(func() { eventsCheckInterval = previous })

	app, database := newTestApplicationWithStore(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, app.server.URL+"/api/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := app.client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = response.Body.Close() })
	if response.StatusCode != http.StatusOK || response.Header.Get("Content-Type") != "text/event-stream" {
		t.Fatalf("status %d, content type %q", response.StatusCode, response.Header.Get("Content-Type"))
	}
	events := make(chan sseEvent, 16)
	readSSEEvents(t, bufio.NewReader(response.Body), events)

	// Initial snapshot: devices, then an SMS hint.
	first, _ := nextEvent(t, events, 2*time.Second)
	var devices struct {
		DeviceLimit int               `json:"device_limit"`
		Devices     []json.RawMessage `json:"devices"`
	}
	if first.name != "devices" || json.Unmarshal([]byte(first.data), &devices) != nil || len(devices.Devices) != 0 {
		t.Fatalf("first event = %+v", first)
	}
	if second, _ := nextEvent(t, events, 2*time.Second); second.name != "sms" {
		t.Fatalf("second event = %+v", second)
	}

	// Nothing changes: many check intervals pass without an event.
	if event, ok := nextEvent(t, events, 300*time.Millisecond); ok {
		t.Fatalf("unchanged state produced %+v", event)
	}

	// A new device shows up in the next devices event.
	if err := database.UpsertDevice(ctx, store.Device{ID: "dev1", Name: "Phone"}); err != nil {
		t.Fatal(err)
	}
	event, ok := nextEvent(t, events, 2*time.Second)
	if !ok || event.name != "devices" || !strings.Contains(event.data, `"dev1"`) {
		t.Fatalf("after adding a device got %+v (ok=%v)", event, ok)
	}

	// A new SMS row is pushed once.
	if _, err := database.SaveSMSMessageWithResult(ctx, store.SMSMessage{
		DeviceID: "dev1", Direction: "inbound", Peer: "10086", Body: "hi", Timestamp: time.Now(),
	}); err != nil {
		t.Fatal(err)
	}
	if event, ok := nextEvent(t, events, 2*time.Second); !ok || event.name != "sms" {
		t.Fatalf("after an SMS got %+v (ok=%v)", event, ok)
	}
	if event, ok := nextEvent(t, events, 300*time.Millisecond); ok {
		t.Fatalf("one SMS produced a second event %+v", event)
	}

	// Marking it read (an update, not an insert) is pushed too.
	messages, err := database.ListSMSMessages(ctx, store.SMSFilter{DeviceID: "dev1"})
	if err != nil || len(messages) != 1 {
		t.Fatalf("list SMS: %v, %d", err, len(messages))
	}
	if err := database.MarkSMSMessagesRead(ctx, []int64{messages[0].ID}); err != nil {
		t.Fatal(err)
	}
	if event, ok := nextEvent(t, events, 2*time.Second); !ok || event.name != "sms" {
		t.Fatalf("after marking read got %+v (ok=%v)", event, ok)
	}
}
