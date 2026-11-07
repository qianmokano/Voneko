package netd

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net"
	"os"
	"sync"
	"syscall"
)

// System performs the privileged operations. The darwin implementation
// creates real utun interfaces and runs ifconfig/route; tests use a fake.
type System interface {
	OpenUTUN(unit int) (*os.File, string, error)
	ConfigureIPv4(iface, address, peer string, mtu int) error
	AddScopedDefault(iface string) error
	RemoveScopedDefault(iface string) error
}

// PeerUID returns the effective UID of the process on the other end of conn.
type PeerUID func(*net.UnixConn) (uint32, error)

// Server serves helper requests.
type Server struct {
	System      System
	AllowedUIDs map[uint32]bool
	PeerUID     PeerUID
	Logger      *slog.Logger
}

func (server *Server) logger() *slog.Logger {
	if server.Logger != nil {
		return server.Logger
	}
	return slog.Default()
}

// Serve accepts connections until ctx ends or the listener fails.
func (server *Server) Serve(ctx context.Context, listener *net.UnixListener) error {
	go func() {
		<-ctx.Done()
		_ = listener.Close()
	}()
	var wg sync.WaitGroup
	defer wg.Wait()
	for {
		conn, err := listener.AcceptUnix()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			server.handle(ctx, conn)
		}()
	}
}

// session tracks what one connection configured, so it can be undone.
type session struct {
	utuns  map[string]bool
	routes map[string]bool
}

func (server *Server) handle(ctx context.Context, conn *net.UnixConn) {
	defer conn.Close()
	uid, err := server.PeerUID(conn)
	if err != nil || !server.AllowedUIDs[uid] {
		server.logger().Warn("rejected helper client", "uid", uid, "error", err)
		_ = writeResponse(conn, Response{Error: "caller is not allowed"}, nil)
		return
	}
	state := &session{utuns: map[string]bool{}, routes: map[string]bool{}}
	defer server.cleanup(state)

	go func() {
		<-ctx.Done()
		_ = conn.Close()
	}()
	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 4096), 64<<10)
	for scanner.Scan() {
		var request Request
		if err := json.Unmarshal(scanner.Bytes(), &request); err != nil {
			_ = writeResponse(conn, Response{Error: "malformed request"}, nil)
			return
		}
		response, file := server.dispatch(state, request)
		err := writeResponse(conn, response, file)
		if file != nil {
			// The caller now owns the interface; dropping our copy ties the
			// utun's lifetime to the caller's descriptor.
			_ = file.Close()
		}
		if err != nil {
			return
		}
	}
}

func (server *Server) dispatch(state *session, request Request) (Response, *os.File) {
	if err := request.validate(); err != nil {
		return Response{Error: err.Error()}, nil
	}
	switch request.Op {
	case OpPing:
		return Response{OK: true}, nil
	case OpOpenUTUN:
		file, name, err := server.System.OpenUTUN(request.Unit)
		if err != nil {
			return Response{Error: err.Error()}, nil
		}
		state.utuns[name] = true
		server.logger().Info("opened utun", "interface", name)
		return Response{OK: true, Interface: name}, file
	case OpConfigureIPv4:
		if !state.utuns[request.Interface] {
			return Response{Error: "interface was not opened by this connection"}, nil
		}
		if err := server.System.ConfigureIPv4(request.Interface, request.Address, request.Peer, request.MTU); err != nil {
			return Response{Error: err.Error()}, nil
		}
		return Response{OK: true, Interface: request.Interface}, nil
	case OpAddScopedDefault:
		if !state.utuns[request.Interface] {
			return Response{Error: "interface was not opened by this connection"}, nil
		}
		if err := server.System.AddScopedDefault(request.Interface); err != nil {
			return Response{Error: err.Error()}, nil
		}
		state.routes[request.Interface] = true
		return Response{OK: true, Interface: request.Interface}, nil
	}
	return Response{Error: "unsupported operation"}, nil
}

func (server *Server) cleanup(state *session) {
	for iface := range state.routes {
		if err := server.System.RemoveScopedDefault(iface); err != nil {
			server.logger().Debug("remove scoped route", "interface", iface, "error", err)
		}
	}
}

func writeResponse(conn *net.UnixConn, response Response, file *os.File) error {
	payload, err := json.Marshal(response)
	if err != nil {
		return err
	}
	payload = append(payload, '\n')
	if file == nil {
		_, err = conn.Write(payload)
		return err
	}
	rights := syscall.UnixRights(int(file.Fd()))
	written, oob, err := conn.WriteMsgUnix(payload, rights, nil)
	if err != nil {
		return err
	}
	if written != len(payload) || oob != len(rights) {
		return errors.New("netd: short write with descriptor")
	}
	return nil
}
