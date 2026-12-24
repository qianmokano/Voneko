package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"sync"

	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"vocat/internal/config"
)

// mcpBridgeHost is a placeholder authority: requests never leave the Unix
// socket, but net/http needs a syntactically valid URL.
const mcpBridgeHost = "http://vonekod"

// runMCPBridge connects an MCP client speaking stdio (Claude Desktop, Claude
// Code, ...) to the daemon's Streamable HTTP endpoint on the owner-only Unix
// socket. Messages are relayed verbatim in both directions, so every tool the
// daemon exposes is available unchanged:
//
//	claude mcp add voneko -- /Applications/Voneko.app/Contents/Helpers/voneko mcp
func runMCPBridge(ctx context.Context, args []string, stdin io.ReadCloser, stdout io.WriteCloser, stderr io.Writer) error {
	flags := flag.NewFlagSet("voneko mcp", flag.ContinueOnError)
	flags.SetOutput(stderr)
	readOnly := flags.Bool("read-only", false, "expose only the read-only tool set")
	socketPath := flags.String("socket", config.SocketPathFromEnvironment(), "daemon API socket")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v", flags.Args())
	}
	if _, err := os.Stat(*socketPath); err != nil {
		// Keep running anyway: the daemon may be starting. Each request then
		// receives a JSON-RPC error instead of the client hanging.
		fmt.Fprintf(stderr, "voneko mcp: daemon socket %s is not available yet: %v\n", *socketPath, err)
	}

	endpoint := mcpBridgeHost + "/mcp"
	if *readOnly {
		endpoint = mcpBridgeHost + "/mcp/readonly"
	}
	downstream, err := (&mcp.StreamableClientTransport{
		Endpoint:   endpoint,
		HTTPClient: unixSocketHTTPClient(*socketPath),
	}).Connect(ctx)
	if err != nil {
		return fmt.Errorf("connect to daemon: %w", err)
	}
	upstream, err := (&mcp.IOTransport{Reader: stdin, Writer: stdout}).Connect(ctx)
	if err != nil {
		_ = downstream.Close()
		return fmt.Errorf("open stdio: %w", err)
	}
	return relayMCP(ctx, upstream, downstream, stderr)
}

// unixSocketHTTPClient returns a client whose every connection dials the
// daemon socket regardless of the URL host.
func unixSocketHTTPClient(socketPath string) *http.Client {
	dialer := &net.Dialer{}
	return &http.Client{
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return dialer.DialContext(ctx, "unix", socketPath)
			},
			DisableCompression: true,
		},
	}
}

// relayMCP copies messages between the stdio client (upstream) and the
// daemon (downstream) until the client closes stdin or either side fails.
// A call the daemon cannot accept is answered with a JSON-RPC error so the
// client never waits forever for a response.
func relayMCP(ctx context.Context, upstream, downstream mcp.Connection, stderr io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var once sync.Once
	var result error
	finish := func(err error) {
		once.Do(func() {
			result = err
			cancel()
			_ = upstream.Close()
			_ = downstream.Close()
		})
	}

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		for {
			message, err := upstream.Read(ctx)
			if err != nil {
				if errors.Is(err, io.EOF) || errors.Is(err, context.Canceled) {
					finish(nil)
				} else {
					finish(fmt.Errorf("read from client: %w", err))
				}
				return
			}
			if err := downstream.Write(ctx, message); err != nil {
				request, isRequest := message.(*jsonrpc.Request)
				if !isRequest || !request.IsCall() {
					fmt.Fprintf(stderr, "voneko mcp: forward message: %v\n", err)
					continue
				}
				reply := &jsonrpc.Response{
					ID: request.ID,
					Error: &jsonrpc.Error{
						Code:    jsonrpc.CodeInternalError,
						Message: "voneko daemon unavailable: " + err.Error(),
					},
				}
				if writeErr := upstream.Write(ctx, reply); writeErr != nil {
					finish(fmt.Errorf("write to client: %w", writeErr))
					return
				}
			}
		}
	}()
	go func() {
		defer wg.Done()
		for {
			message, err := downstream.Read(ctx)
			if err != nil {
				if errors.Is(err, io.EOF) || errors.Is(err, context.Canceled) {
					finish(nil)
				} else {
					finish(fmt.Errorf("read from daemon: %w", err))
				}
				return
			}
			if err := upstream.Write(ctx, message); err != nil {
				finish(fmt.Errorf("write to client: %w", err))
				return
			}
		}
	}()
	wg.Wait()
	return result
}
