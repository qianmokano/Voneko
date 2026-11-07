//go:build darwin

package ike

import (
	"context"
	"fmt"
	"net"
	"os/exec"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// Direct mode means direct: VPN/TUN tools (Clash, Surge, ...) install
// routes that capture all traffic, and UDP 500/4500 rarely survives them.
// macOS binds the IKE socket to the interface owning the real default route,
// which bypasses such tunnels. When the default route itself is a tunnel
// there is no physical path to prefer and the socket follows the system.

// defaultRouteInterface is replaced in tests.
var defaultRouteInterface = func(ipv6 bool) (string, error) {
	family := "-inet"
	if ipv6 {
		family = "-inet6"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/sbin/route", "-n", "get", family, "default").Output()
	if err != nil {
		return "", err
	}
	for _, line := range strings.Split(string(output), "\n") {
		if name, ok := strings.CutPrefix(strings.TrimSpace(line), "interface:"); ok {
			return strings.TrimSpace(name), nil
		}
	}
	return "", fmt.Errorf("no interface in default route")
}

func tunnelInterface(name string) bool {
	for _, prefix := range []string{"utun", "ipsec", "ppp", "tun", "tap", "gif", "stf"} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

// directPhysicalInterface returns the interface direct-mode IKE binds to, or
// nil to follow the system routes.
func directPhysicalInterface(remote *net.UDPAddr) *net.Interface {
	if remote == nil || remote.IP.IsLoopback() || remote.IP.IsLinkLocalUnicast() {
		return nil
	}
	name, err := defaultRouteInterface(remote.IP.To4() == nil)
	if err != nil || name == "" || tunnelInterface(name) {
		return nil
	}
	iface, err := net.InterfaceByName(name)
	if err != nil || iface.Flags&net.FlagUp == 0 {
		return nil
	}
	return iface
}

func bindDirectDialer(dialer *net.Dialer, remote *net.UDPAddr) {
	iface := directPhysicalInterface(remote)
	if iface == nil {
		return
	}
	previous := dialer.Control
	ipv6 := remote.IP.To4() == nil
	dialer.Control = func(network, address string, raw syscall.RawConn) error {
		if previous != nil {
			if err := previous(network, address, raw); err != nil {
				return err
			}
		}
		var optionErr error
		if err := raw.Control(func(fd uintptr) {
			if ipv6 {
				optionErr = unix.SetsockoptInt(int(fd), unix.IPPROTO_IPV6, unix.IPV6_BOUND_IF, iface.Index)
			} else {
				optionErr = unix.SetsockoptInt(int(fd), unix.IPPROTO_IP, unix.IP_BOUND_IF, iface.Index)
			}
		}); err != nil {
			return err
		}
		if optionErr != nil {
			return fmt.Errorf("ike: bind IKE socket to %s: %w", iface.Name, optionErr)
		}
		return nil
	}
}
