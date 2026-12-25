package netd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"sync"
	"syscall"
	"time"
)

// Client talks to voneko-netd. Calls are serialized; the connection's
// lifetime scopes everything it configured.
type Client struct {
	mu      sync.Mutex
	conn    *net.UnixConn
	pending []byte // readLoop only

	replies chan reply
	done    chan struct{}
	readErr error // set before done closes
}

// reply is one response line and the descriptor passed with it, if any.
type reply struct {
	line []byte
	file *os.File
}

// ErrCallerRejected means the helper is running but refused this process:
// in the packaged app, its code signature check failed.
var ErrCallerRejected = errors.New("voneko-netd rejected this process")

// rejectedResponse is the helper's error text for a refused caller.
const rejectedResponse = "caller is not allowed"

// Explain adds the likely cause to an error from Dial.
func Explain(err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, ErrCallerRejected) {
		return fmt.Errorf("%w: its code signature check failed. If Voneko was just updated, restart Voneko's background service so it runs the new version", err)
	}
	return fmt.Errorf("%w (is voneko-netd installed and running?)", err)
}

// Dial connects to the helper socket.
func Dial(ctx context.Context, path string) (*Client, error) {
	if path == "" {
		path = DefaultSocketPath
	}
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, "unix", path)
	if err != nil {
		return nil, fmt.Errorf("connect to voneko-netd at %s: %w", path, err)
	}
	client := &Client{conn: conn.(*net.UnixConn), replies: make(chan reply, 1), done: make(chan struct{})}
	go client.readLoop()
	if response, _, err := client.call(ctx, Request{Op: OpPing}); err != nil {
		_ = client.Close()
		if response.Error == rejectedResponse {
			return nil, ErrCallerRejected
		}
		return nil, err
	}
	return client, nil
}

// Close disconnects; the helper then removes this connection's routes.
func (client *Client) Close() error { return client.conn.Close() }

// Done is closed when the connection ends, by Close or because the helper
// went away (an app update restarts it). The helper has then dropped, or is
// dropping, every route and IPsec plan this connection configured, so the
// owner must rebuild on a new connection.
func (client *Client) Done() <-chan struct{} { return client.done }

// OpenUTUN creates utun<unit> and returns its descriptor and name. Closing
// the file destroys the interface.
func (client *Client) OpenUTUN(ctx context.Context, unit int) (*os.File, string, error) {
	response, file, err := client.call(ctx, Request{Op: OpOpenUTUN, Unit: unit})
	if err != nil {
		return nil, "", err
	}
	if file == nil {
		return nil, "", errors.New("netd: open_utun returned no descriptor")
	}
	return file, response.Interface, nil
}

// ConfigureIPv4 assigns a point-to-point address and MTU to a utun.
func (client *Client) ConfigureIPv4(ctx context.Context, iface, address, peer string, mtu int) error {
	_, _, err := client.call(ctx, Request{Op: OpConfigureIPv4, Interface: iface, Address: address, Peer: peer, MTU: mtu})
	return err
}

// ConfigureIPv6 assigns an IPv6 address, prefix length and MTU to a utun. A
// zero mtu keeps the current one.
func (client *Client) ConfigureIPv6(ctx context.Context, iface, address string, prefix, mtu int) error {
	_, _, err := client.call(ctx, Request{Op: OpConfigureIPv6, Interface: iface, Address: address, Prefix: prefix, MTU: mtu})
	return err
}

// AddScopedDefault installs an IPv4 default route scoped to iface.
func (client *Client) AddScopedDefault(ctx context.Context, iface string) error {
	return client.AddScopedDefaultFamily(ctx, iface, FamilyInet)
}

// AddScopedDefaultFamily installs a default route for family scoped to iface.
func (client *Client) AddScopedDefaultFamily(ctx context.Context, iface, family string) error {
	_, _, err := client.call(ctx, Request{Op: OpAddScopedDefault, Interface: iface, Family: family})
	return err
}

// InstallIPsec installs a transport-mode ESP plan and returns its id. The
// plan is removed when this connection closes.
func (client *Client) InstallIPsec(ctx context.Context, plan IPsecPlan) (string, error) {
	response, _, err := client.call(ctx, Request{Op: OpInstallIPsec, IPsec: &plan})
	if err != nil {
		return "", err
	}
	return response.ID, nil
}

// RemoveIPsec removes a plan installed on this connection.
func (client *Client) RemoveIPsec(ctx context.Context, id string) error {
	_, _, err := client.call(ctx, Request{Op: OpRemoveIPsec, ID: id})
	return err
}

func (client *Client) call(ctx context.Context, request Request) (Response, *os.File, error) {
	client.mu.Lock()
	defer client.mu.Unlock()
	deadline := time.Now().Add(15 * time.Second)
	if ctxDeadline, ok := ctx.Deadline(); ok && ctxDeadline.Before(deadline) {
		deadline = ctxDeadline
	}
	_ = client.conn.SetWriteDeadline(deadline)
	payload, err := json.Marshal(request)
	if err != nil {
		return Response{}, nil, err
	}
	_, writeErr := client.conn.Write(append(payload, '\n'))
	// Read even after a failed write: a helper that refuses this process says
	// so and hangs up without waiting for a request.
	line, file, err := client.receive(deadline)
	if err != nil {
		if writeErr != nil {
			err = writeErr
		}
		return Response{}, nil, fmt.Errorf("netd %s: %w", request.Op, err)
	}
	var response Response
	if err := json.Unmarshal(line, &response); err != nil {
		if file != nil {
			_ = file.Close()
		}
		return Response{}, nil, fmt.Errorf("netd %s: malformed response", request.Op)
	}
	if !response.OK {
		if file != nil {
			_ = file.Close()
		}
		return response, nil, fmt.Errorf("netd %s: %s", request.Op, response.Error)
	}
	return response, file, nil
}

// receive waits for the response to the request just written. After a timeout
// the connection is closed: a late response would answer the wrong request.
func (client *Client) receive(deadline time.Time) ([]byte, *os.File, error) {
	timer := time.NewTimer(time.Until(deadline))
	defer timer.Stop()
	select {
	case received := <-client.replies:
		return received.line, received.file, nil
	case <-client.done:
		// The last response may have arrived together with the hangup.
		select {
		case received := <-client.replies:
			return received.line, received.file, nil
		default:
			return nil, nil, client.readErr
		}
	case <-timer.C:
		_ = client.conn.Close()
		return nil, nil, os.ErrDeadlineExceeded
	}
}

// readLoop reads for the connection's whole life, so a helper that goes away
// between calls is noticed at once.
func (client *Client) readLoop() {
	defer close(client.done)
	for {
		line, file, err := client.readLine()
		if err != nil {
			client.readErr = err
			return
		}
		select {
		case client.replies <- reply{line, file}:
		default:
			// Calls are serialized, so a second waiting response was never
			// asked for.
			if file != nil {
				_ = file.Close()
			}
			client.readErr = errors.New("unexpected response")
			_ = client.conn.Close()
			return
		}
	}
}

// readLine reads one response line, collecting any descriptor passed with it.
func (client *Client) readLine() ([]byte, *os.File, error) {
	var file *os.File
	buffer := make([]byte, 4096)
	oob := make([]byte, syscall.CmsgSpace(4))
	for {
		if index := bytes.IndexByte(client.pending, '\n'); index >= 0 {
			line := append([]byte(nil), client.pending[:index]...)
			client.pending = client.pending[index+1:]
			return line, file, nil
		}
		count, oobCount, _, _, err := client.conn.ReadMsgUnix(buffer, oob)
		if oobCount > 0 {
			received, parseErr := parseRights(oob[:oobCount])
			if parseErr == nil && received != nil {
				if file != nil {
					_ = file.Close()
				}
				file = received
			}
		}
		if count > 0 {
			client.pending = append(client.pending, buffer[:count]...)
			continue
		}
		if err != nil {
			if file != nil {
				_ = file.Close()
			}
			return nil, nil, err
		}
	}
}

func parseRights(oob []byte) (*os.File, error) {
	messages, err := syscall.ParseSocketControlMessage(oob)
	if err != nil {
		return nil, err
	}
	for _, message := range messages {
		fds, err := syscall.ParseUnixRights(&message)
		if err != nil {
			continue
		}
		for index, fd := range fds {
			if index == 0 {
				syscall.CloseOnExec(fd)
				// Non-blocking lets the runtime poller own the descriptor, so
				// Close interrupts a pending Read.
				if err := syscall.SetNonblock(fd, true); err != nil {
					_ = syscall.Close(fd)
					return nil, err
				}
				return os.NewFile(uintptr(fd), "utun"), nil
			}
			_ = syscall.Close(fd)
		}
	}
	return nil, nil
}
