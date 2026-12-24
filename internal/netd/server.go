package netd

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"os"
	"strconv"
	"sync"
	"syscall"
)

// System performs the privileged operations. The darwin implementation
// creates real utun interfaces and runs ifconfig/route; tests use a fake.
type System interface {
	OpenUTUN(unit int) (*os.File, string, error)
	ConfigureIPv4(iface, address, peer string, mtu int) error
	ConfigureIPv6(iface, address string, prefix, mtu int) error
	AddScopedDefault(iface, family string) error
	RemoveScopedDefault(iface, family string) error
	// UTUNOwnsAddress reports whether address is assigned to a utun in the
	// Voneko unit range.
	UTUNOwnsAddress(address netip.Addr) bool
	// InstallIPsec adds every entry or none: on failure it removes only the
	// entries this call added, leaving pre-existing ones alone.
	InstallIPsec(plan IPsecPlan) error
	RemoveIPsec(plan IPsecPlan) error
}

// PeerUID returns the effective UID of the process on the other end of conn.
type PeerUID func(*net.UnixConn) (uint32, error)

// Authorizer decides whether the process on the other end of conn may use the
// helper. It returns nil to allow it.
type Authorizer func(*net.UnixConn) error

// AllowUIDs authorizes callers whose effective UID is in uids. Development
// installs use it; the packaged helper checks the caller's code signature.
func AllowUIDs(peer PeerUID, uids map[uint32]bool) Authorizer {
	return func(conn *net.UnixConn) error {
		uid, err := peer(conn)
		if err != nil {
			return err
		}
		if !uids[uid] {
			return fmt.Errorf("uid %d is not allowed", uid)
		}
		return nil
	}
}

// Server serves helper requests.
type Server struct {
	System    System
	Authorize Authorizer
	Logger    *slog.Logger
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
	routes map[scopedRoute]bool
	ipsec  map[string]IPsecPlan
	nextID int
}

type scopedRoute struct{ iface, family string }

func (server *Server) handle(ctx context.Context, conn *net.UnixConn) {
	defer conn.Close()
	if server.Authorize == nil {
		_ = writeResponse(conn, Response{Error: rejectedResponse}, nil)
		return
	}
	if err := server.Authorize(conn); err != nil {
		server.logger().Warn("rejected helper client", "error", err)
		_ = writeResponse(conn, Response{Error: rejectedResponse}, nil)
		return
	}
	state := &session{utuns: map[string]bool{}, routes: map[scopedRoute]bool{}, ipsec: map[string]IPsecPlan{}}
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
	case OpConfigureIPv6:
		if !state.utuns[request.Interface] {
			return Response{Error: "interface was not opened by this connection"}, nil
		}
		if err := server.System.ConfigureIPv6(request.Interface, request.Address, request.Prefix, request.MTU); err != nil {
			return Response{Error: err.Error()}, nil
		}
		return Response{OK: true, Interface: request.Interface}, nil
	case OpAddScopedDefault:
		if !state.utuns[request.Interface] {
			return Response{Error: "interface was not opened by this connection"}, nil
		}
		family := request.Family
		if family == "" {
			family = FamilyInet
		}
		if err := server.System.AddScopedDefault(request.Interface, family); err != nil {
			return Response{Error: err.Error()}, nil
		}
		state.routes[scopedRoute{request.Interface, family}] = true
		return Response{OK: true, Interface: request.Interface}, nil
	case OpInstallIPsec:
		plan := *request.IPsec
		for _, address := range plan.LocalAddresses() {
			if !server.System.UTUNOwnsAddress(address) {
				return Response{Error: fmt.Sprintf("local address %s is not on a Voneko utun", address)}, nil
			}
		}
		// InstallIPsec is all-or-nothing and never touches entries it did
		// not add, so a failure needs no cleanup here.
		if err := server.System.InstallIPsec(plan); err != nil {
			return Response{Error: err.Error()}, nil
		}
		state.nextID++
		id := strconv.Itoa(state.nextID)
		state.ipsec[id] = plan
		server.logger().Info("installed IPsec plan", "sas", len(plan.SAs), "policies", len(plan.Policies))
		return Response{OK: true, ID: id}, nil
	case OpRemoveIPsec:
		plan, ok := state.ipsec[request.ID]
		if !ok {
			return Response{Error: "unknown IPsec plan"}, nil
		}
		delete(state.ipsec, request.ID)
		if err := server.System.RemoveIPsec(plan); err != nil {
			return Response{Error: err.Error()}, nil
		}
		return Response{OK: true, ID: request.ID}, nil
	}
	return Response{Error: "unsupported operation"}, nil
}

func (server *Server) cleanup(state *session) {
	for _, plan := range state.ipsec {
		if err := server.System.RemoveIPsec(plan); err != nil {
			server.logger().Warn("remove IPsec plan", "error", err)
		}
	}
	for route := range state.routes {
		if err := server.System.RemoveScopedDefault(route.iface, route.family); err != nil {
			server.logger().Debug("remove scoped route", "interface", route.iface, "family", route.family, "error", err)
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
