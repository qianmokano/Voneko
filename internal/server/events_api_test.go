package server

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"vocat/internal/device"
	"vocat/internal/modem"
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

// /api/events sends a devices event only when the summaries change, so a field
// that differs on every read (a timestamp stamped at read time, say) would push
// an event every second and make the app reload constantly, with no error
// anywhere. withoutVolatileFields lists the known ones. This reads the
// summaries of an online and an offline device on both sides of a wall-clock
// second and fails on any other field that changed while nothing happened, so
// an upstream addition to the summary is caught here.
func TestDeviceSummariesAreStableWhenNothingChanges(t *testing.T) {
	ctx := context.Background()
	database, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = database.Close() })
	for _, config := range []store.Device{
		{ID: "online", Name: "EC25", DeviceType: store.DeviceTypePCIeEC20EC25, DeviceBackend: "qmi", VoWiFiEnabled: true},
		{ID: "offline", Name: "ML307", DeviceType: store.DeviceTypePCIeEC20EC25},
	} {
		if err := database.UpsertDevice(ctx, config); err != nil {
			t.Fatal(err)
		}
	}
	rsrp := -95
	online := device.Device{
		ID:         "online",
		Discovered: true,
		Candidate:  modem.Candidate{USBPath: "usb:1-1", QMIControl: "usb:1-1:if4"},
		Snapshot: &device.Snapshot{
			IMEI: "860000000000001", ICCID: "89860000000000000001", IMSI: "460000000000001",
			Responsive: true, Model: "EC25", SIMReady: true, SIMStatus: "READY",
			OperatorName: "Test", OperatorCode: "46000", AccessTech: "LTE", RSRP: &rsrp,
			UpdatedAt: time.Now().Add(-time.Minute),
		},
	}
	s, err := New(Options{Store: database, Devices: fakeDeviceController{entry: online}, MaxRequestBodyBytes: 4096})
	if err != nil {
		t.Fatal(err)
	}

	read := func() map[string]any {
		raw, err := json.Marshal(withoutVolatileFields(s.deviceSummaries()))
		if err != nil {
			t.Fatal(err)
		}
		var byID map[string]any
		var list []map[string]any
		if err := json.Unmarshal(raw, &list); err != nil {
			t.Fatal(err)
		}
		byID = make(map[string]any, len(list))
		for _, summary := range list {
			byID[fmt.Sprint(summary["id"])] = summary
		}
		return byID
	}
	before := read()
	if len(before) != 2 {
		t.Fatalf("summaries = %v, want online and offline", before)
	}
	if summary, _ := before["online"].(map[string]any); summary["modem"] == nil {
		t.Fatalf("online device has no modem status, so the test reads too little: %v", summary)
	}
	second := time.Now().Unix()
	for time.Now().Unix() == second {
		time.Sleep(10 * time.Millisecond)
	}
	after := read()

	var changed []string
	collectChanges("", before, after, &changed)
	if len(changed) > 0 {
		sort.Strings(changed)
		t.Fatalf("device summaries changed while nothing happened, so /api/events would push every second; "+
			"drop these fields in withoutVolatileFields or stop them changing: %s", strings.Join(changed, ", "))
	}
}

// collectChanges records the paths at which two decoded JSON values differ.
func collectChanges(path string, before, after any, changed *[]string) {
	beforeMap, beforeIsMap := before.(map[string]any)
	afterMap, afterIsMap := after.(map[string]any)
	if beforeIsMap && afterIsMap {
		keys := map[string]bool{}
		for key := range beforeMap {
			keys[key] = true
		}
		for key := range afterMap {
			keys[key] = true
		}
		for key := range keys {
			next := key
			if path != "" {
				next = path + "." + key
			}
			collectChanges(next, beforeMap[key], afterMap[key], changed)
		}
		return
	}
	if !reflect.DeepEqual(before, after) {
		*changed = append(*changed, path)
	}
}
