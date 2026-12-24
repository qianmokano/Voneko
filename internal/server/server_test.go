package server

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"vocat/internal/loghub"
	"vocat/internal/store"
)

func TestUserOperationLoggerExcludesReadTraffic(t *testing.T) {
	hub := loghub.New(slog.NewTextHandler(io.Discard, nil), 100)
	server := &Server{logger: slog.New(hub)}
	handler := server.logUserOperation(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))

	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, "/api/devices", nil))
	if history := hub.History(10, slog.LevelDebug, ""); len(history) != 0 {
		t.Fatalf("GET traffic produced diagnostic logs: %#v", history)
	}

	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodPatch, "/api/devices/dev1/network", nil))
	history := hub.History(10, slog.LevelDebug, "")
	if len(history) != 1 {
		t.Fatalf("mutation log count = %d, want 1", len(history))
	}
	if history[0].Message != "user operation completed" || history[0].Fields["category"] != "network" {
		t.Fatalf("mutation log = %#v", history[0])
	}
	handler.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodDelete, "/api/logs/history", nil))
	if history = hub.History(10, slog.LevelDebug, ""); len(history) != 1 {
		t.Fatalf("log clear endpoint produced an operation log: %#v", history)
	}
}

type testApplication struct {
	server *httptest.Server
	client *http.Client
}

// newTestApplication serves the API without any login layer, exactly as the
// daemon does on its owner-only Unix socket.
func newTestApplication(t *testing.T) testApplication {
	t.Helper()
	app, _ := newTestApplicationWithStore(t)
	return app
}

func newTestApplicationWithStore(t *testing.T) (testApplication, *store.Store) {
	t.Helper()
	database, err := store.Open(context.Background(), ":memory:")
	if err != nil {
		t.Fatalf("store.Open() error = %v", err)
	}
	t.Cleanup(func() {
		_ = database.Close()
	})
	handler, err := New(Options{
		Store:               database,
		MaxRequestBodyBytes: 4096,
	})
	if err != nil {
		t.Fatal(err)
	}
	httpServer := httptest.NewServer(handler)
	t.Cleanup(httpServer.Close)
	return testApplication{server: httpServer, client: httpServer.Client()}, database
}

func testRequest(t *testing.T, method, url string) *http.Response {
	t.Helper()
	request, err := http.NewRequestWithContext(t.Context(), method, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = response.Body.Close() })
	return response
}

func TestHealthHeadersAndNoWebShell(t *testing.T) {
	app := newTestApplication(t)

	response, err := app.client.Get(app.server.URL + "/api/health")
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("health status = %d", response.StatusCode)
	}
	if response.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatal("security headers not present")
	}
	if response.Header.Get("Access-Control-Allow-Origin") != "" {
		t.Fatal("CORS must not be enabled")
	}

	// The web UI and login endpoints were removed with the macOS app.
	for _, path := range []string{"/", "/settings/deep/link", "/api/auth/login", "/api/auth/session", "/api/settings/tokens", "/api/settings/sso"} {
		response, err := app.client.Get(app.server.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		if response.StatusCode != http.StatusNotFound {
			t.Fatalf("GET %s status = %d, want 404", path, response.StatusCode)
		}
	}
}

func TestUnifiedAPIErrors(t *testing.T) {
	app := newTestApplication(t)

	response, err := app.client.Get(app.server.URL + "/api/not-present")
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusNotFound {
		t.Fatalf("not-found status = %d", response.StatusCode)
	}
	var envelope errorEnvelope
	if err := json.NewDecoder(response.Body).Decode(&envelope); err != nil {
		t.Fatal(err)
	}
	if envelope.Error.Code != "not_found" {
		t.Fatalf("error = %+v", envelope.Error)
	}

	request, err := http.NewRequest(http.MethodPut, app.server.URL+"/api/settings/preferences",
		strings.NewReader(`{"language":"zh","extra":true}`))
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Content-Type", "application/json")
	response, err = app.client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid JSON status = %d", response.StatusCode)
	}
}

func TestUIPreferencesReadAndPersistedWrite(t *testing.T) {
	app := newTestApplication(t)

	readLanguage := func() (int, string) {
		response, err := app.client.Get(app.server.URL + "/api/settings/preferences")
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		var body struct {
			Data struct {
				Language string `json:"language"`
			} `json:"data"`
		}
		if err := json.NewDecoder(response.Body).Decode(&body); err != nil {
			t.Fatal(err)
		}
		return response.StatusCode, body.Data.Language
	}

	status, language := readLanguage()
	if status != http.StatusOK || language != "en" {
		t.Fatalf("default preferences = %d %q", status, language)
	}

	putLanguage := func(value string) int {
		request, err := http.NewRequest(
			http.MethodPut,
			app.server.URL+"/api/settings/preferences",
			strings.NewReader(`{"language":`+strconv.Quote(value)+`}`),
		)
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("Content-Type", "application/json")
		response, err := app.client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		return response.StatusCode
	}

	if status := putLanguage("fr"); status != http.StatusBadRequest {
		t.Fatalf("invalid language status = %d", status)
	}
	if status := putLanguage("zh"); status != http.StatusOK {
		t.Fatalf("write status = %d", status)
	}
	if status, language := readLanguage(); status != http.StatusOK || language != "zh" {
		t.Fatalf("persisted preferences = %d %q", status, language)
	}
}
