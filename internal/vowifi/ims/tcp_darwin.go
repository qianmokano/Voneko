//go:build darwin

package ims

import (
	"fmt"
	"net"

	"golang.org/x/sys/unix"
)

// Leave room below a 1280-byte outer path MTU for transport-mode ESP and the
// outer SWu tunnel, so protected TCP segments are never fragmented.
const protectedTCPMaxSegment = 1020

// macOS refuses a TCP_MAXSEG above the default (512 for IPv4) before the
// connection is up, and never uses it for the MSS advertised in the SYN: that
// comes from the utun's MTU, which MTU compatibility lowers. So there is
// nothing to set on unconnected sockets; limitProtectedTCPSegment caps what
// this side sends once connected.
func configureProtectedTCPDialer(*net.Dialer) {}

func configureProtectedTCPListener(*net.ListenConfig) {}

func limitProtectedTCPSegment(connection net.Conn) error {
	tcp, ok := connection.(*net.TCPConn)
	if !ok {
		return nil
	}
	raw, err := tcp.SyscallConn()
	if err != nil {
		return fmt.Errorf("ims: access protected TCP socket: %w", err)
	}
	var optionErr error
	if err := raw.Control(func(fd uintptr) {
		current, err := unix.GetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_MAXSEG)
		if err == nil && current <= protectedTCPMaxSegment {
			return
		}
		optionErr = unix.SetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_MAXSEG, protectedTCPMaxSegment)
	}); err != nil {
		return fmt.Errorf("ims: access protected TCP socket: %w", err)
	}
	if optionErr != nil {
		return fmt.Errorf("ims: set protected TCP maximum segment size: %w", optionErr)
	}
	return nil
}
