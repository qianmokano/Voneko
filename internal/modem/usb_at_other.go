//go:build !darwin

package modem

import "fmt"

func openUSBATTransport(path string) (Transport, error) {
	return nil, fmt.Errorf("USB AT ports are unsupported on this platform: %s", path)
}
