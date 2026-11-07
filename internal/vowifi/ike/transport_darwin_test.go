//go:build darwin

package ike

import (
	"context"
	"errors"
	"net"
	"syscall"
	"testing"
	"time"
)

func TestDirectBindingSkipsTunnelDefaults(t *testing.T) {
	previous := defaultRouteInterface
	t.Cleanup(func() { defaultRouteInterface = previous })
	remote := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 500}

	defaultRouteInterface = func(bool) (string, error) { return "utun4", nil }
	if directPhysicalInterface(remote) != nil {
		t.Fatal("bound to a tunnel default route")
	}
	defaultRouteInterface = func(bool) (string, error) { return "", errors.New("no route") }
	if directPhysicalInterface(remote) != nil {
		t.Fatal("bound without a default route")
	}
	defaultRouteInterface = func(bool) (string, error) { return "lo0", nil }
	if iface := directPhysicalInterface(remote); iface == nil || iface.Name != "lo0" {
		t.Fatalf("physical interface = %v", iface)
	}
	if directPhysicalInterface(&net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 500}) != nil {
		t.Fatal("bound a loopback ePDG")
	}
}

func TestDirectBindingAppliesToSocket(t *testing.T) {
	previous := defaultRouteInterface
	t.Cleanup(func() { defaultRouteInterface = previous })
	defaultRouteInterface = func(bool) (string, error) { return "lo0", nil }
	listener, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	remote := listener.LocalAddr().(*net.UDPAddr)
	called := false
	dialer := net.Dialer{Control: nil}
	bindDirectDialer(&dialer, &net.UDPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 500}) // binds to lo0
	if dialer.Control == nil {
		t.Fatal("no socket control installed")
	}
	inner := dialer.Control
	dialer.Control = func(network, address string, raw syscall.RawConn) error {
		called = true
		return inner(network, address, raw)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	conn, err := dialer.DialContext(ctx, "udp4", remote.String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if !called {
		t.Fatal("control not invoked")
	}
	if _, err := conn.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	buffer := make([]byte, 8)
	_ = listener.SetReadDeadline(time.Now().Add(time.Second))
	if count, _, err := listener.ReadFromUDP(buffer); err != nil || string(buffer[:count]) != "ping" {
		t.Fatalf("loopback-bound socket did not deliver: %q %v", buffer[:count], err)
	}
}
