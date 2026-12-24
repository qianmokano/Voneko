// Package netd is the privileged network helper (voneko-netd) and its client.
//
// vonekod runs as the console user and owns the modem; creating utun
// interfaces, assigning their addresses and installing routes needs root. The
// helper exposes only that narrow surface over a Unix socket:
//
//   - open_utun: create utun<N> and hand its descriptor back over SCM_RIGHTS.
//     The helper keeps no copy, so the interface lives exactly as long as the
//     caller's descriptor;
//   - configure_ipv4: point-to-point address and MTU on a utun this
//     connection opened;
//   - configure_ipv6: an IPv6 address and prefix length on such a utun;
//   - add_scoped_default: an interface-scoped default route (route -ifscope)
//     for inet or inet6. The system default route is never changed, so only
//     sockets bound to the interface (IP_BOUND_IF, or bound to one of its
//     addresses) use the link;
//   - install_ipsec / remove_ipsec: transport-mode ESP SAs and policies
//     (ipsec-3gpp) whose local addresses sit on a Voneko utun.
//
// Requests are newline-delimited JSON. Everything a connection configured is
// removed when it disconnects.
package netd

import (
	"fmt"
	"net/netip"
	"os"
	"regexp"
	"strings"
)

// DefaultSocketPath is where voneko-netd listens.
const DefaultSocketPath = "/var/run/voneko-netd.sock"

// SocketPath is the helper socket clients use: VONEKO_NETD_SOCKET when set
// (development), otherwise DefaultSocketPath.
func SocketPath() string {
	if value := strings.TrimSpace(os.Getenv("VONEKO_NETD_SOCKET")); value != "" {
		return value
	}
	return DefaultSocketPath
}

// Operations.
const (
	OpOpenUTUN         = "open_utun"
	OpConfigureIPv4    = "configure_ipv4"
	OpConfigureIPv6    = "configure_ipv6"
	OpAddScopedDefault = "add_scoped_default"
	OpInstallIPsec     = "install_ipsec"
	OpRemoveIPsec      = "remove_ipsec"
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
	Prefix    int    `json:"prefix,omitempty"`
	// Family is "inet" (default) or "inet6" for add_scoped_default.
	Family string     `json:"family,omitempty"`
	IPsec  *IPsecPlan `json:"ipsec,omitempty"`
	// ID names an installed IPsec plan for remove_ipsec.
	ID string `json:"id,omitempty"`
}

// Response answers one Request. open_utun responses carry the utun
// descriptor as SCM_RIGHTS ancillary data.
type Response struct {
	OK        bool   `json:"ok"`
	Error     string `json:"error,omitempty"`
	Interface string `json:"interface,omitempty"`
	ID        string `json:"id,omitempty"`
}

// Address families for add_scoped_default.
const (
	FamilyInet  = "inet"
	FamilyInet6 = "inet6"
)

const (
	// MinUTUNUnit and MaxUTUNUnit bound the units Voneko may request, keeping
	// clear of the low units macOS and VPN clients use.
	MinUTUNUnit = 100
	MaxUTUNUnit = 999
	MinMTU      = 576
	MinIPv6MTU  = 1280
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
	case OpConfigureIPv6:
		if !ValidUTUNName(request.Interface) {
			return fmt.Errorf("invalid interface %q", request.Interface)
		}
		local, err := netip.ParseAddr(request.Address)
		if err != nil || !local.Is6() || local.Is4In6() || local.Zone() != "" || local.IsUnspecified() || local.IsMulticast() || local.IsLinkLocalUnicast() {
			return fmt.Errorf("invalid IPv6 address %q", request.Address)
		}
		if request.Prefix < 1 || request.Prefix > 128 {
			return fmt.Errorf("IPv6 prefix %d outside 1-128", request.Prefix)
		}
		if request.MTU != 0 && (request.MTU < MinIPv6MTU || request.MTU > MaxMTU) {
			return fmt.Errorf("IPv6 MTU %d outside %d-%d", request.MTU, MinIPv6MTU, MaxMTU)
		}
		return nil
	case OpAddScopedDefault:
		if !ValidUTUNName(request.Interface) {
			return fmt.Errorf("invalid interface %q", request.Interface)
		}
		if request.Family != "" && request.Family != FamilyInet && request.Family != FamilyInet6 {
			return fmt.Errorf("invalid family %q", request.Family)
		}
		return nil
	case OpInstallIPsec:
		if request.IPsec == nil {
			return fmt.Errorf("missing IPsec plan")
		}
		return request.IPsec.validate()
	case OpRemoveIPsec:
		if request.ID == "" {
			return fmt.Errorf("missing IPsec plan id")
		}
		return nil
	default:
		return fmt.Errorf("unknown operation %q", request.Op)
	}
}
