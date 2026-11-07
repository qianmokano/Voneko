//go:build darwin

package exportproxy

import (
	"bufio"
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode"

	"golang.org/x/sys/unix"

	"vocat/internal/config"
)

func platformSupported() error { return nil }

// boundDialer pins sockets to the cellular interface with IP_BOUND_IF /
// IPV6_BOUND_IF, the macOS equivalent of SO_BINDTODEVICE: traffic leaves
// through that interface regardless of the default route, and fails instead
// of falling back to another interface when it is gone.
func boundDialer(networkInterface string) net.Dialer {
	return net.Dialer{Control: func(network, _ string, raw syscall.RawConn) error {
		link, err := net.InterfaceByName(networkInterface)
		if err != nil {
			return fmt.Errorf("export proxy interface %q: %w", networkInterface, err)
		}
		var bindError error
		err = raw.Control(func(fd uintptr) {
			if strings.HasSuffix(network, "6") {
				bindError = unix.SetsockoptInt(int(fd), unix.IPPROTO_IPV6, unix.IPV6_BOUND_IF, link.Index)
				return
			}
			bindError = unix.SetsockoptInt(int(fd), unix.IPPROTO_IP, unix.IP_BOUND_IF, link.Index)
		})
		if err != nil {
			return err
		}
		return bindError
	}}
}

func boundResolver(networkInterface string) *net.Resolver {
	dialer := boundDialer(networkInterface)
	return &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		var lastError error
		for _, server := range exportRouteDNSServers(networkInterface) {
			connection, err := dialer.DialContext(ctx, network, net.JoinHostPort(server, "53"))
			if err == nil {
				return connection, nil
			}
			lastError = err
		}
		return nil, lastError
	}}
}

// cellularDNSDirectory holds "cellular-<interface>.dns" files, one server per
// line, written by the data path when a session comes up.
func cellularDNSDirectory() string {
	return filepath.Join(config.DataDir(), "run")
}

var fallbackDNSServers = []string{"1.1.1.1", "8.8.8.8"}

func exportRouteDNSServers(networkInterface string) []string {
	if !validInterfaceName(networkInterface) {
		return fallbackDNSServers
	}
	root, err := os.OpenRoot(cellularDNSDirectory())
	if err != nil {
		return fallbackDNSServers
	}
	defer root.Close()
	file, err := root.Open("cellular-" + networkInterface + ".dns")
	if err != nil {
		return fallbackDNSServers
	}
	defer file.Close()
	servers := make([]string, 0, 2)
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		if value := strings.TrimSpace(scanner.Text()); net.ParseIP(value) != nil {
			servers = append(servers, value)
		}
	}
	if len(servers) == 0 {
		return fallbackDNSServers
	}
	return servers
}

// validInterfaceName accepts BSD interface names (IFNAMSIZ 16 with the
// terminator) and keeps a stored value from becoming a path component.
func validInterfaceName(value string) bool {
	if value == "" || len(value) > 15 || value == "." || value == ".." {
		return false
	}
	for _, character := range value {
		if character > unicode.MaxASCII || !(character >= 'a' && character <= 'z' ||
			character >= 'A' && character <= 'Z' || character >= '0' && character <= '9' ||
			character == '-' || character == '_' || character == '.') {
			return false
		}
	}
	return true
}
