//go:build darwin

package ims

import (
	"fmt"
	"net"
	"syscall"

	"golang.org/x/sys/unix"
)

// Leave room inside the 1380-byte VoWiFi utun for transport-mode ESP (CBC
// padding, IV, ICV) so protected TCP segments are never fragmented.
const protectedTCPMaxSegment = 1100

func configureProtectedTCPDialer(dialer *net.Dialer) {
	// Before connect, so the MSS advertised in the SYN accounts for ESP.
	dialer.Control = func(_, _ string, raw syscall.RawConn) error {
		var optionErr error
		if err := raw.Control(func(fd uintptr) {
			optionErr = unix.SetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_MAXSEG, protectedTCPMaxSegment)
		}); err != nil {
			return fmt.Errorf("ims: access protected TCP socket: %w", err)
		}
		if optionErr != nil {
			return fmt.Errorf("ims: set protected TCP maximum segment size: %w", optionErr)
		}
		return nil
	}
}
