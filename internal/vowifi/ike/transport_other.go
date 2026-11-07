//go:build !darwin

package ike

import "net"

func bindDirectDialer(*net.Dialer, *net.UDPAddr) {}
