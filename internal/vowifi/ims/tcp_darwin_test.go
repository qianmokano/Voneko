//go:build darwin

package ims

import (
	"context"
	"net"
	"testing"

	"golang.org/x/sys/unix"
)

// Setting the segment size before connecting fails on macOS for IPv4, which
// used to break every TCP registration in MTU compatibility mode.
func TestMTUCompatibilityLimitsConnectedSegments(t *testing.T) {
	for _, address := range []string{"127.0.0.1", "::1"} {
		t.Run(address, func(t *testing.T) {
			listener, err := listenProtectedTCP(context.Background(), net.ParseIP(address), 0, true)
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			connection, err := dialSIP(context.Background(), "tcp", address, 0, listener.Addr().String(), true)
			if err != nil {
				t.Fatal(err)
			}
			defer connection.Close()
			raw, err := connection.(*net.TCPConn).SyscallConn()
			if err != nil {
				t.Fatal(err)
			}
			segment := 0
			_ = raw.Control(func(fd uintptr) {
				segment, err = unix.GetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_MAXSEG)
			})
			if err != nil || segment != protectedTCPMaxSegment {
				t.Fatalf("segment size = %d, %v; want %d", segment, err, protectedTCPMaxSegment)
			}
		})
	}
}
