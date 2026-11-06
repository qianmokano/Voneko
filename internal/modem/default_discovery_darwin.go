//go:build darwin

package modem

import "vocat/internal/usbdev"

func NewSystemDiscoverer() Discoverer {
	return NewSystemDiscovererWithOptions(DiscoveryOptions{})
}

func NewSystemDiscovererWithOptions(options DiscoveryOptions) Discoverer {
	return &ATProbingDiscoverer{
		Base:            USBDiscoverer{Enumerate: usbdev.Enumerate},
		Probe:           probeATPort,
		ProbeUnknownUSB: options.ProbeUnknownUSB,
	}
}
