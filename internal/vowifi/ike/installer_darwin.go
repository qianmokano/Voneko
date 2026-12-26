//go:build darwin

package ike

import (
	"context"
	"errors"
	"fmt"
	"hash/fnv"
	"io"
	"log/slog"
	"net"
	"os"
	"sync"
	"time"

	"golang.org/x/sys/unix"

	"vocat/internal/netd"
	"vocat/internal/tunbridge"
)

// macOS has no XFRM, and kernel IPsec (PF_KEY tunnel mode) cannot own the
// user-space UDP/4500 association. Every CHILD_SA therefore runs in user
// space: ESP is sealed/opened in this process and inner packets enter the host
// through a utun created by voneko-netd. To keep the ePDG sending ESP inside
// UDP, IKE_SA_INIT always reports a NAT (RFC 7296 2.23, as strongSwan's
// encap=yes does).
const platformRequiresUDPEncapsulation = true

const (
	darwinTunnelMTU           = 1380
	darwinTunnelCompatIPv6MTU = 1280
	darwinTunnelCompatIPv4MTU = 1160
	// VoWiFi tunnels use units 900-999; cellular data uses 100-899.
	darwinTunnelUnitBase  = 900
	darwinTunnelUnitRange = 100
	darwinTunnelSetup     = 15 * time.Second
)

// utunHost is the voneko-netd surface the tunnel needs.
type utunHost interface {
	OpenUTUN(ctx context.Context, unit int) (*os.File, string, error)
	ConfigureIPv4(ctx context.Context, iface, address, peer string, mtu int) error
	ConfigureIPv6(ctx context.Context, iface, address string, prefix, mtu int) error
	AddScopedDefaultFamily(ctx context.Context, iface, family string) error
	// Done is closed when the helper connection ends.
	Done() <-chan struct{}
	Close() error
}

var dialUTUNHost = func(ctx context.Context) (utunHost, error) {
	return netd.Dial(ctx, netd.SocketPath())
}

func defaultChildSAInstaller() ChildSAInstaller { return darwinUserspaceInstaller{} }

type darwinUserspaceInstaller struct{}

type darwinUserspaceHandle struct {
	incomingRTP incomingRTPReceivers

	config ChildSAConfig
	tunnel *espTunnel
	tun    *os.File
	host   utunHost
	relay  NATTPacketRelay

	runContext context.Context
	cancel     context.CancelFunc
	wait       sync.WaitGroup

	mu          sync.Mutex
	closed      bool
	terminalErr error
	failures    chan error
}

func (*darwinUserspaceHandle) DataplaneMode() string { return "userspace" }

func (handle *darwinUserspaceHandle) registerIncomingRTP(
	local *net.UDPAddr,
	deliver func(*net.UDPAddr, []byte) bool,
) (func(), bool) {
	handle.mu.Lock()
	defer handle.mu.Unlock()
	if handle.closed {
		return nil, false
	}
	return handle.incomingRTP.register(handle.config, local, deliver)
}

// tunnelMTU is one value per utun. IPv6 needs at least 1280, so a dual-stack
// tunnel can't use the smaller IPv4 value.
func tunnelMTU(config ChildSAConfig) int {
	if !config.MTUCompatibility {
		return darwinTunnelMTU
	}
	if config.InnerLocalIPv6 != nil {
		return darwinTunnelCompatIPv6MTU
	}
	return darwinTunnelCompatIPv4MTU
}

func darwinTunnelUnit(name string) int {
	hash := fnv.New32a()
	_, _ = io.WriteString(hash, name)
	return darwinTunnelUnitBase + int(hash.Sum32()%darwinTunnelUnitRange)
}

func (darwinUserspaceInstaller) Install(ctx context.Context, config ChildSAConfig) (ChildSAHandle, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if config.Relay == nil {
		return nil, errors.New("ike: user-space ESP requires a NAT-T packet relay")
	}
	if !config.UDPEncapsulation {
		return nil, errors.New("ike: user-space ESP requires negotiated UDP encapsulation")
	}
	if len(config.PCSCF) == 0 {
		return nil, errors.New("ike: user-space ESP requires at least one negotiated P-CSCF address")
	}
	if err := validateUserspaceRoutes(config); err != nil {
		return nil, err
	}
	tunnel, err := newESPTunnel(config, nil)
	if err != nil {
		return nil, err
	}
	setupContext, cancelSetup := context.WithTimeout(ctx, darwinTunnelSetup)
	defer cancelSetup()
	host, err := dialUTUNHost(setupContext)
	if err != nil {
		return nil, fmt.Errorf("ike: %w", netd.Explain(err))
	}
	tun, name, err := host.OpenUTUN(setupContext, darwinTunnelUnit(config.Name))
	if err != nil {
		_ = host.Close()
		return nil, fmt.Errorf("ike: create utun: %w", err)
	}
	config.Name = name
	runContext, cancel := context.WithCancel(context.Background())
	handle := &darwinUserspaceHandle{
		config:     cloneChildSAConfig(config),
		tunnel:     tunnel,
		tun:        tun,
		host:       host,
		relay:      config.Relay,
		runContext: runContext,
		cancel:     cancel,
		failures:   make(chan error, 1),
	}
	if err := handle.configure(setupContext); err != nil {
		_ = handle.Close(context.Background())
		return nil, err
	}
	handle.wait.Add(3)
	go handle.copyTUNToRelay()
	go handle.copyRelayToTUN()
	go handle.watchHost()
	return handle, nil
}

// configure assigns the inner addresses and scoped default routes. Sockets
// bound to an inner address are scoped to the utun by the kernel, so IMS
// traffic can only leave through the tunnel, where seal() enforces the
// traffic selectors; nothing else on the host routes into it.
func (handle *darwinUserspaceHandle) configure(ctx context.Context) error {
	name := handle.config.Name
	mtu := tunnelMTU(handle.config)
	if local := handle.config.InnerLocalIPv4; local != nil {
		if err := handle.host.ConfigureIPv4(ctx, name, local.String(), local.String(), mtu); err != nil {
			return fmt.Errorf("ike: assign utun IPv4 address: %w", err)
		}
		if err := handle.host.AddScopedDefaultFamily(ctx, name, netd.FamilyInet); err != nil {
			return fmt.Errorf("ike: install scoped IPv4 route: %w", err)
		}
	}
	if local := handle.config.InnerLocalIPv6; local != nil {
		prefix := int(handle.config.InnerIPv6Prefix)
		if prefix == 0 || prefix > 128 {
			prefix = 128
		}
		if err := handle.host.ConfigureIPv6(ctx, name, local.String(), prefix, mtu); err != nil {
			return fmt.Errorf("ike: assign utun IPv6 address: %w", err)
		}
		if err := handle.host.AddScopedDefaultFamily(ctx, name, netd.FamilyInet6); err != nil {
			return fmt.Errorf("ike: install scoped IPv6 route: %w", err)
		}
	}
	return nil
}

func (handle *darwinUserspaceHandle) logger() *slog.Logger {
	if handle.config.Logger != nil {
		return handle.config.Logger
	}
	return slog.Default()
}

// watchHost fails the tunnel when voneko-netd goes away. The utun outlives the
// helper, but its scoped routes and the IPsec plans of the IMS session inside
// the tunnel don't, so the session has to be rebuilt.
func (handle *darwinUserspaceHandle) watchHost() {
	defer handle.wait.Done()
	select {
	case <-handle.host.Done():
		if handle.runContext.Err() == nil {
			handle.fail(errors.New("ike: voneko-netd disconnected"))
		}
	case <-handle.runContext.Done():
	}
}

func (handle *darwinUserspaceHandle) copyTUNToRelay() {
	defer handle.wait.Done()
	buffer := make([]byte, 65535)
	reportedMTUError := false
	for {
		count, err := handle.tun.Read(buffer)
		if err != nil {
			if handle.runContext.Err() == nil && !errors.Is(err, os.ErrClosed) {
				handle.fail(fmt.Errorf("ike: read utun packet: %w", err))
			}
			return
		}
		packet, ok := tunbridge.Unframe(buffer[:count])
		if !ok || !userspaceOutboundPacketAllowed(packet, handle.config) {
			continue
		}
		protected, err := handle.tunnel.seal(packet)
		if err != nil {
			// Router solicitations and traffic outside the negotiated
			// selectors are filtered, not session failures.
			if errors.Is(err, errESPPolicyDrop) {
				continue
			}
			handle.fail(err)
			return
		}
		if err := handle.relay.SendESP(handle.runContext, protected); err != nil {
			if handle.runContext.Err() != nil {
				return
			}
			if errors.Is(err, unix.EMSGSIZE) {
				// The outer path rejected this datagram. Smaller packets can
				// still use the same Child SA.
				if !reportedMTUError {
					handle.logger().Warn("Dropped an ESP datagram that exceeds the outer path MTU",
						"interface", handle.config.Name, "esp_bytes", len(protected))
					reportedMTUError = true
				}
				continue
			}
			handle.fail(fmt.Errorf("ike: relay outbound ESP: %w", err))
			return
		}
	}
}

func (handle *darwinUserspaceHandle) copyRelayToTUN() {
	defer handle.wait.Done()
	buffer := make([]byte, 65535)
	frame := make([]byte, tunbridge.HeaderSize+65535)
	for {
		count, err := handle.relay.ReceiveESP(handle.runContext, buffer)
		if err != nil {
			if handle.runContext.Err() == nil {
				handle.fail(fmt.Errorf("ike: relay inbound ESP: %w", err))
			}
			return
		}
		cleartext, err := openUserspaceInbound(handle.tunnel, &handle.incomingRTP, buffer[:count])
		if err != nil {
			// Forged, replayed or out-of-selector input is dropped.
			continue
		}
		if cleartext == nil {
			// Refused by policy, or delivered to an incoming-call recording.
			continue
		}
		copy(frame[tunbridge.HeaderSize:], cleartext)
		framed, ok := tunbridge.Frame(frame[:tunbridge.HeaderSize+len(cleartext)])
		if !ok {
			continue
		}
		if _, err := handle.tun.Write(framed); err != nil {
			if handle.runContext.Err() != nil || errors.Is(err, os.ErrClosed) {
				return
			}
			// utun refuses individual packets (ENOBUFS); keep the SA alive.
			handle.logger().Debug("utun rejected inbound packet", "interface", handle.config.Name, "error", err)
		}
	}
}

func (handle *darwinUserspaceHandle) fail(err error) {
	handle.mu.Lock()
	notify := handle.terminalErr == nil
	if notify {
		handle.terminalErr = err
	}
	handle.mu.Unlock()
	if notify {
		select {
		case handle.failures <- err:
		default:
		}
	}
	handle.cancel()
}

func (handle *darwinUserspaceHandle) Failures() <-chan error { return handle.failures }

// Close stops the workers, destroys the utun (closing its descriptor) and
// drops the helper connection, which removes the scoped routes.
func (handle *darwinUserspaceHandle) Close(context.Context) error {
	handle.mu.Lock()
	if handle.closed {
		handle.mu.Unlock()
		return nil
	}
	handle.closed = true
	handle.mu.Unlock()
	handle.cancel()
	// The descriptor is non-blocking and poller-managed, so Close wakes a
	// pending Read.
	tunErr := handle.tun.Close()
	handle.wait.Wait()
	handle.incomingRTP.mu.Lock()
	handle.incomingRTP.listeners = nil
	handle.incomingRTP.mu.Unlock()
	hostErr := handle.host.Close()
	if errors.Is(tunErr, os.ErrClosed) {
		tunErr = nil
	}
	if errors.Is(hostErr, net.ErrClosed) {
		hostErr = nil
	}
	return errors.Join(tunErr, hostErr)
}

var _ ChildSAInstaller = darwinUserspaceInstaller{}
var _ ChildSAHandle = (*darwinUserspaceHandle)(nil)
var _ DataplaneEvidence = (*darwinUserspaceHandle)(nil)
var _ DataplaneFailureNotifier = (*darwinUserspaceHandle)(nil)
