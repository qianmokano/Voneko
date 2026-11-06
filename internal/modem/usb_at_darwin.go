//go:build darwin

package modem

import "vocat/internal/usbdev"

// openUSBATTransport opens an AT port reached through libusb. DTR|RTS matches
// what the Linux option driver asserts when a ttyUSB node is opened.
func openUSBATTransport(path string) (Transport, error) {
	return usbdev.OpenBulkStream(path, usbdev.LineDTR|usbdev.LineRTS)
}
