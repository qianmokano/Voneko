//go:build !linux && !darwin

package ims

import "net"

func configureProtectedTCPDialer(_ *net.Dialer) {}

func configureProtectedTCPListener(_ *net.ListenConfig) {}

func limitProtectedTCPSegment(net.Conn) error { return nil }
