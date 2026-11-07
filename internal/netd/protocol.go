// Package netd is the privileged network helper (vocat-netd) and its client.
//
// vocatd runs as the console user and owns the modem; creating utun
// interfaces, assigning their addresses and installing routes needs root. The
// helper exposes only that narrow surface over a Unix socket:
//
//   - open_utun: create utun<N> and hand its descriptor back over SCM_RIGHTS.
//     The helper keeps no copy, so the interface lives exactly as long as the
//     caller's descriptor;
//   - configure_ipv4: point-to-point address and MTU on a utun this
//     connection opened;
//   - add_scoped_default: an interface-scoped default route (route -ifscope).
//     The system default route is never changed, so only sockets bound to the
//     interface (IP_BOUND_IF) use the cellular link.
//
// Requests are newline-delimited JSON. Everything a connection configured is
// removed when it disconnects.
package netd

import (
	"fmt"
	"net/netip"
	"regexp"
)

// DefaultSocketPath is where vocat-netd listens.
const DefaultSocketPath = "/var/run/vocat-netd.sock"

// Operations.
const (
	OpOpenUTUN         = "open_utun"
	OpConfigureIPv4    = "configure_ipv4"
	OpAddScopedDefault = "add_scoped_default"
	OpPing             = "ping"
)

// Request is one helper call.
type Request struct {
	Op        string `json:"op"`
	Unit      int    `json:"unit,omitempty"`
	Interface string `json:"interface,omitempty"`
	Address   string `json:"address,omitempty"`
	Peer      string `json:"peer,omitempty"`
	MTU       int    `json:"mtu,omitempty"`
}

// Response answers one Request. open_utun responses carry the utun
// descriptor as SCM_RIGHTS ancillary data.
type Response struct {
	OK        bool   `json:"ok"`
	Error     string `json:"error,omitempty"`
	Interface string `json:"interface,omitempty"`
}

const (
	// MinUTUNUnit and MaxUTUNUnit bound the units VoCat may request, keeping
	// clear of the low units macOS and VPN clients use.
	MinUTUNUnit = 100
	MaxUTUNUnit = 999
	MinMTU      = 576
	MaxMTU      = 9000
)

var utunNamePattern = regexp.MustCompile(`^utun[0-9]{1,4}$`)

// ValidUTUNName reports whether name is a utun interface name.
func ValidUTUNName(name string) bool { return utunNamePattern.MatchString(name) }

func (request Request) validate() error {
	switch request.Op {
	case OpPing:
		return nil
	case OpOpenUTUN:
		if request.Unit < MinUTUNUnit || request.Unit > MaxUTUNUnit {
			return fmt.Errorf("utun unit %d outside %d-%d", request.Unit, MinUTUNUnit, MaxUTUNUnit)
		}
		return nil
	case OpConfigureIPv4:
		if !ValidUTUNName(request.Interface) {
			return fmt.Errorf("invalid interface %q", request.Interface)
		}
		local, err := netip.ParseAddr(request.Address)
		if err != nil || !local.Is4() || local.IsUnspecified() || local.IsMulticast() {
			return fmt.Errorf("invalid IPv4 address %q", request.Address)
		}
		peer, err := netip.ParseAddr(request.Peer)
		if err != nil || !peer.Is4() || peer.IsUnspecified() || peer.IsMulticast() {
			return fmt.Errorf("invalid IPv4 peer %q", request.Peer)
		}
		if request.MTU != 0 && (request.MTU < MinMTU || request.MTU > MaxMTU) {
			return fmt.Errorf("MTU %d outside %d-%d", request.MTU, MinMTU, MaxMTU)
		}
		return nil
	case OpAddScopedDefault:
		if !ValidUTUNName(request.Interface) {
			return fmt.Errorf("invalid interface %q", request.Interface)
		}
		return nil
	default:
		return fmt.Errorf("unknown operation %q", request.Op)
	}
}
