// Package usbdev gives the rest of Voneko user-space access to cellular modem
// USB interfaces through libusb. macOS ships no kernel driver for the
// vendor-specific AT and QMI interfaces of Qualcomm-based modems, so the daemon
// claims them directly; no root privileges are required.
//
// Interfaces are addressed with paths of the form "usb:<bus>-<port.path>:if<N>"
// (for example "usb:1-1.2:if4"). The location is the physical USB topology, so
// a path stays valid when the modem re-enumerates on the same port.
package usbdev

import (
	"fmt"
	"strconv"
	"strings"
)

// PathPrefix marks a USB interface path.
const PathPrefix = "usb:"

// Path formats the interface path for a device location and interface number.
func Path(location string, interfaceNumber int) string {
	return fmt.Sprintf("%s%s:if%d", PathPrefix, location, interfaceNumber)
}

// IsPath reports whether value is a USB interface path.
func IsPath(value string) bool {
	return strings.HasPrefix(strings.TrimSpace(value), PathPrefix)
}

// ParsePath splits a USB interface path into its device location and
// interface number.
func ParsePath(value string) (location string, interfaceNumber int, err error) {
	value = strings.TrimSpace(value)
	rest, ok := strings.CutPrefix(value, PathPrefix)
	if !ok {
		return "", 0, fmt.Errorf("usbdev: %q is not a USB interface path", value)
	}
	location, ifPart, ok := strings.Cut(rest, ":")
	if !ok || !validLocation(location) {
		return "", 0, fmt.Errorf("usbdev: malformed USB interface path %q", value)
	}
	numberText, ok := strings.CutPrefix(ifPart, "if")
	if !ok {
		return "", 0, fmt.Errorf("usbdev: malformed USB interface path %q", value)
	}
	number, err := strconv.Atoi(numberText)
	if err != nil || number < 0 || number > 255 {
		return "", 0, fmt.Errorf("usbdev: malformed interface number in %q", value)
	}
	return location, number, nil
}

// Location formats a bus number and port path as "<bus>-<p1>.<p2>...".
func Location(bus int, ports []int) string {
	parts := make([]string, len(ports))
	for index, port := range ports {
		parts[index] = strconv.Itoa(port)
	}
	return fmt.Sprintf("%d-%s", bus, strings.Join(parts, "."))
}

func validLocation(location string) bool {
	bus, ports, ok := strings.Cut(location, "-")
	if !ok || bus == "" || ports == "" {
		return false
	}
	if _, err := strconv.Atoi(bus); err != nil {
		return false
	}
	for _, port := range strings.Split(ports, ".") {
		if _, err := strconv.Atoi(port); err != nil {
			return false
		}
	}
	return true
}

// EndpointKind is the transfer type of an endpoint.
type EndpointKind string

const (
	EndpointBulk      EndpointKind = "bulk"
	EndpointInterrupt EndpointKind = "interrupt"
	EndpointOther     EndpointKind = "other"
)

// Endpoint describes one endpoint of an interface's default alternate setting.
type Endpoint struct {
	Address       int
	In            bool
	Kind          EndpointKind
	MaxPacketSize int
}

// InterfaceInfo describes one USB interface.
type InterfaceInfo struct {
	Number    int
	Class     int
	SubClass  int
	Protocol  int
	Endpoints []Endpoint
}

// Find returns the address of the first endpoint with the given kind and
// direction, and whether one exists.
func (info InterfaceInfo) Find(kind EndpointKind, in bool) (int, bool) {
	for _, endpoint := range info.Endpoints {
		if endpoint.Kind == kind && endpoint.In == in {
			return endpoint.Address, true
		}
	}
	return 0, false
}

// IsVendorSpecific reports whether the interface uses the vendor class (0xff),
// which is how Qualcomm-based modems expose their AT, diagnostic and QMI
// interfaces.
func (info InterfaceInfo) IsVendorSpecific() bool { return info.Class == 0xff }

// HasBulkPair reports whether the interface has both a bulk IN and a bulk OUT
// endpoint, the minimum for a serial-like AT channel.
func (info InterfaceInfo) HasBulkPair() bool {
	_, hasIn := info.Find(EndpointBulk, true)
	_, hasOut := info.Find(EndpointBulk, false)
	return hasIn && hasOut
}

// LooksLikeQMI reports whether the interface has the shape of a Qualcomm QMI
// (rmnet) interface: vendor class ff/ff/ff with an interrupt IN endpoint for
// RESPONSE_AVAILABLE notifications and a bulk pair for raw-IP data.
func (info InterfaceInfo) LooksLikeQMI() bool {
	_, hasInterrupt := info.Find(EndpointInterrupt, true)
	return info.Class == 0xff && info.SubClass == 0xff && info.Protocol == 0xff &&
		hasInterrupt && info.HasBulkPair()
}

// DeviceInfo describes one USB device.
type DeviceInfo struct {
	// Location is the physical topology ("<bus>-<port.path>").
	Location string
	// Generation changes each time the device enumerates (the bus address).
	Generation   string
	VendorID     uint16
	ProductID    uint16
	Manufacturer string
	Product      string
	SerialNumber string
	Interfaces   []InterfaceInfo
}

// Interface returns the description of interface number, if present.
func (info DeviceInfo) Interface(number int) (InterfaceInfo, bool) {
	for _, item := range info.Interfaces {
		if item.Number == number {
			return item, true
		}
	}
	return InterfaceInfo{}, false
}

// HexID formats a USB vendor or product ID as four lower-case hex digits.
func HexID(id uint16) string { return fmt.Sprintf("%04x", id) }
