//go:build !linux && !darwin

package ims

import "net"

func configureProtectedTCPDialer(_ *net.Dialer) {}
