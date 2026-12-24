package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type echoInput struct {
	Text string `json:"text"`
}

type echoOutput struct {
	Text string `json:"text"`
}

// serveTestMCP serves two MCP servers on a Unix socket the way the daemon
// mounts them: /mcp with a write tool, /mcp/readonly without it.
func serveTestMCP(t *testing.T) string {
	t.Helper()
	newServer := func(withWrite bool) *mcp.Server {
		server := mcp.NewServer(&mcp.Implementation{Name: "voneko", Version: "test"}, nil)
		mcp.AddTool(server, &mcp.Tool{Name: "echo"}, func(_ context.Context, _ *mcp.CallToolRequest, input echoInput) (*mcp.CallToolResult, echoOutput, error) {
			return nil, echoOutput{Text: input.Text}, nil
		})
		if withWrite {
			mcp.AddTool(server, &mcp.Tool{Name: "sms_send"}, func(_ context.Context, _ *mcp.CallToolRequest, _ echoInput) (*mcp.CallToolResult, echoOutput, error) {
				return nil, echoOutput{}, nil
			})
		}
		return server
	}
	full, readOnly := newServer(true), newServer(false)
	mux := http.NewServeMux()
	mux.Handle("/mcp", mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return full }, nil))
	mux.Handle("/mcp/readonly", mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return readOnly }, nil))

	socketPath := filepath.Join(shortTempDir(t), "run", "vonekod.sock")
	listener, err := listenUnix(socketPath)
	if err != nil {
		t.Fatal(err)
	}
	httpServer := &http.Server{Handler: mux}
	go func() { _ = httpServer.Serve(listener) }()
	t.Cleanup(func() { _ = httpServer.Close() })
	return socketPath
}

// connectThroughBridge starts runMCPBridge on in-memory pipes and returns an
// MCP client session talking to it, exactly as Claude Desktop would over stdio.
func connectThroughBridge(t *testing.T, args ...string) *mcp.ClientSession {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	t.Cleanup(cancel)
	clientToBridge, bridgeStdin := io.Pipe()
	bridgeToClient, bridgeStdout := io.Pipe()
	done := make(chan error, 1)
	go func() {
		done <- runMCPBridge(ctx, args, clientToBridge, bridgeStdout, io.Discard)
	}()
	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "0"}, nil)
	session, err := client.Connect(ctx, &mcp.IOTransport{Reader: bridgeToClient, Writer: bridgeStdin}, nil)
	if err != nil {
		t.Fatalf("connect through bridge: %v", err)
	}
	t.Cleanup(func() {
		_ = session.Close()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("bridge did not exit after the client closed stdin")
		}
	})
	return session
}

func toolNames(t *testing.T, session *mcp.ClientSession) map[string]bool {
	t.Helper()
	result, err := session.ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]bool{}
	for _, tool := range result.Tools {
		names[tool.Name] = true
	}
	return names
}

func TestMCPBridgeRelaysFullToolSet(t *testing.T) {
	socketPath := serveTestMCP(t)
	session := connectThroughBridge(t, "--socket", socketPath)

	names := toolNames(t, session)
	if !names["echo"] || !names["sms_send"] {
		t.Fatalf("full tool set = %v", names)
	}
	result, err := session.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "echo",
		Arguments: map[string]any{"text": "hello"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.IsError || !strings.Contains(string(mustJSON(t, result.StructuredContent)), "hello") {
		t.Fatalf("tool result = %+v", result)
	}
}

func TestMCPBridgeReadOnlySelectsReadOnlyEndpoint(t *testing.T) {
	socketPath := serveTestMCP(t)
	session := connectThroughBridge(t, "--socket", socketPath, "--read-only")
	names := toolNames(t, session)
	if !names["echo"] || names["sms_send"] {
		t.Fatalf("read-only tool set = %v", names)
	}
}

func TestMCPBridgeAnswersCallsWhenDaemonIsDown(t *testing.T) {
	socketPath := filepath.Join(shortTempDir(t), "missing.sock")
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	clientToBridge, bridgeStdin := io.Pipe()
	bridgeToClient, bridgeStdout := io.Pipe()
	go func() {
		_ = runMCPBridge(ctx, []string{"--socket", socketPath}, clientToBridge, bridgeStdout, io.Discard)
	}()

	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "0"}, nil)
	_, err := client.Connect(ctx, &mcp.IOTransport{Reader: bridgeToClient, Writer: bridgeStdin}, nil)
	if err == nil {
		t.Fatal("initialize succeeded without a daemon")
	}
	if !strings.Contains(err.Error(), "daemon unavailable") {
		t.Fatalf("initialize error = %v, want a daemon-unavailable JSON-RPC error", err)
	}
	if ctx.Err() != nil {
		t.Fatal("client waited for the context deadline instead of receiving an error")
	}
}

func TestUnixSocketHTTPClientIgnoresURLHost(t *testing.T) {
	socketPath := filepath.Join(shortTempDir(t), "api.sock")
	listener, err := net.Listen("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "ok")
	})}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()

	response, err := unixSocketHTTPClient(socketPath).Get("http://example.invalid/anything")
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, _ := io.ReadAll(response.Body)
	if string(body) != "ok" {
		t.Fatalf("body = %q", body)
	}
}

func mustJSON(t *testing.T, value any) []byte {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return data
}
