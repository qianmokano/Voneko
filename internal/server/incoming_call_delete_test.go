package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"vocat/internal/store"
)

func TestIncomingCallDeleteAPI(t *testing.T) {
	app, db := newTestApplicationWithStore(t)
	ctx := t.Context()
	request := func(method, path string, want int) []byte {
		t.Helper()
		w := httptest.NewRecorder()
		app.server.Config.Handler.ServeHTTP(w, httptest.NewRequest(method, path, nil))
		if w.Code != want {
			t.Fatalf("%s %s returned %d, want %d", method, path, w.Code, want)
		}
		if method == http.MethodDelete && want == http.StatusOK {
			var result struct {
				Data struct {
					Deleted bool `json:"deleted"`
				} `json:"data"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil || !result.Data.Deleted {
				t.Fatalf("DELETE %s did not confirm deletion: %s", path, w.Body)
			}
		}
		return w.Body.Bytes()
	}
	history := func() map[int64]store.IncomingCall {
		t.Helper()
		raw := request(http.MethodGet, "/api/calls", http.StatusOK)
		var list struct {
			Items []store.IncomingCall `json:"items"`
		}
		if err := json.Unmarshal(raw, &list); err != nil {
			t.Fatal(err)
		}
		calls := make(map[int64]store.IncomingCall, len(list.Items))
		for _, call := range list.Items {
			calls[call.ID] = call
		}
		return calls
	}
	create := func(device string, action store.IncomingCallAction, status store.IncomingCallStatus) int64 {
		t.Helper()
		id, err := db.CreateIncomingCall(ctx, store.IncomingCall{
			DeviceID: device, Caller: "+12025550100", Environment: "vowifi",
			Action: action, Status: status,
		})
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	both := func(path string, status int) {
		t.Helper()
		request(http.MethodDelete, path+"/audio", status)
		request(http.MethodDelete, path, status)
	}

	// A call can be persisted before the modem has applied its policy.
	for _, action := range []store.IncomingCallAction{store.IncomingCallReject, store.IncomingCallRecord} {
		id := create("sim-a", action, store.IncomingCallReceived)
		path := fmt.Sprintf("/api/calls/%d", id)
		both(path, http.StatusConflict)
		if err := db.CompleteIncomingCall(ctx, id, store.IncomingCallCanceled, nil); err != nil {
			t.Fatal(err)
		}
		request(http.MethodDelete, path, http.StatusOK)
	}

	// Keep a second device with the same caller and a different recording.
	otherID := create("sim-b", store.IncomingCallRecord, store.IncomingCallRecording)
	otherPath := fmt.Sprintf("/api/calls/%d", otherID)
	otherAudio := cellularPCMToWAV([]byte{9, 8, 7, 6})
	if err := db.CompleteIncomingCall(ctx, otherID, store.IncomingCallRecorded, otherAudio); err != nil {
		t.Fatal(err)
	}
	other := history()[otherID]

	// Advance the job in the store directly, without a transcription service.
	if err := db.UpdateVoiceSettings(ctx, store.VoiceSettings{Enabled: true, AccountID: testVoiceAccount}, testVoiceToken); err != nil {
		t.Fatal(err)
	}
	audio := cellularPCMToWAV([]byte{1, 2, 3, 4})
	transcribing := func() (int64, string) {
		t.Helper()
		id := create("sim-a", store.IncomingCallRecord, store.IncomingCallRecording)
		path := fmt.Sprintf("/api/calls/%d", id)
		both(path, http.StatusConflict) // Still recording.
		if err := db.CompleteIncomingCall(ctx, id, store.IncomingCallRecorded, audio); err != nil {
			t.Fatal(err)
		}
		job, err := db.ClaimVoiceJob(ctx, time.Now())
		if err != nil || job.ID != id {
			t.Fatalf("claimed job %d, want %d: %v", job.ID, id, err)
		}
		return id, path
	}
	id, path := transcribing()
	const text = "请下午回电。"
	if err := db.FinishVoiceJob(ctx, id, text); err != nil {
		t.Fatal(err)
	}
	if got := request(http.MethodGet, path+"/audio", http.StatusOK); !bytes.Equal(got, audio) {
		t.Fatal("transcription changed the original recording")
	}

	request(http.MethodDelete, path+"/audio", http.StatusOK)
	request(http.MethodGet, path+"/audio", http.StatusNotFound)
	request(http.MethodDelete, path+"/audio", http.StatusNotFound)
	calls := history()
	call := calls[id]
	if len(calls) != 2 || calls[otherID] != other || call.DeviceID != "sim-a" || call.HasAudio || call.AudioFormat != "" ||
		call.Transcript != text || call.TranscriptionStatus != "completed" {
		t.Fatalf("audio-only deletion changed call history or kept audio metadata: %+v", calls)
	}

	request(http.MethodDelete, path, http.StatusOK)
	both(path, http.StatusNotFound)
	if calls := history(); len(calls) != 1 || calls[otherID] != other {
		t.Fatalf("unexpected history after deleting one call: %+v", calls)
	}
	if got := request(http.MethodGet, otherPath+"/audio", http.StatusOK); !bytes.Equal(got, otherAudio) {
		t.Fatal("deleting one call changed another device's recording")
	}

	// Deleting an intact call must remove its audio in the same operation.
	request(http.MethodDelete, otherPath, http.StatusOK)
	request(http.MethodGet, otherPath+"/audio", http.StatusNotFound)
	if calls := history(); len(calls) != 0 {
		t.Fatalf("deleted call still listed: %+v", calls)
	}

	// Processing a completed recording does not block deletion. A late
	// transcription must not recreate either the audio or the deleted row.
	for _, suffix := range []string{"/audio", ""} {
		id, path := transcribing()
		request(http.MethodDelete, path+suffix, http.StatusOK)
		if err := db.FinishVoiceJob(ctx, id, "late transcript"); err != nil {
			t.Fatal(err)
		}
		request(http.MethodGet, path+"/audio", http.StatusNotFound)
		call, present := history()[id]
		if present != (suffix == "/audio") || call.HasAudio || call.Transcript != "" || call.TranscriptionStatus == "processing" {
			t.Fatalf("late transcription changed deletion result for %s: %+v", path+suffix, call)
		}
	}
}

func TestDeletingCallCancelsOnlyItsOwnUpload(t *testing.T) {
	f := newSettingsAPITest(t)
	ctx := t.Context()
	if err := f.database.UpdateVoiceSettings(ctx, store.VoiceSettings{Enabled: true, AccountID: testVoiceAccount}, testVoiceToken); err != nil {
		t.Fatal(err)
	}
	create := func(deviceID string) int64 {
		t.Helper()
		id, err := f.database.CreateIncomingCall(ctx, store.IncomingCall{DeviceID: deviceID, Environment: "vowifi", Action: store.IncomingCallRecord, Status: store.IncomingCallRecording})
		if err != nil {
			t.Fatal(err)
		}
		if err = f.database.CompleteIncomingCall(ctx, id, store.IncomingCallRecorded, cellularPCMToWAV([]byte{3, 1, 4, 1})); err != nil {
			t.Fatal(err)
		}
		return id
	}
	a, b := create("dji"), create("ec20")
	client := &http.Client{Transport: voiceMockTransport(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		for _, id := range []int64{b, a} {
			req := httptest.NewRequest(http.MethodDelete, fmt.Sprintf("/api/calls/%d/audio", id), nil)
			w := httptest.NewRecorder()
			f.server.deleteIncomingCall(w, req, id, true)
			if w.Code != http.StatusOK {
				t.Fatalf("deletion returned %d", w.Code)
			}
			if (r.Context().Err() != nil) != (id == a) {
				t.Fatal("upload cancellation targeted the wrong call")
			}
		}
		return nil, r.Context().Err()
	})}
	if err := f.server.transcribeNextCall(ctx, client); err != nil {
		t.Fatal(err)
	}
	calls, err := f.database.ListIncomingCalls(ctx, 0, 5)
	if err != nil || len(calls) != 2 {
		t.Fatalf("history rows=%d err=%v", len(calls), err)
	}
	for _, call := range calls {
		if call.HasAudio || call.TranscriptionStatus != "" || call.Transcript != "" {
			t.Fatal("canceled job changed deleted audio")
		}
	}
}
