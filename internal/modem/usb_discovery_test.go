package modem

import (
	"context"
	"strings"
	"testing"

	"vocat/internal/usbdev"
)

func ec25USBInfo() usbdev.DeviceInfo {
	bulk := func(out, in int) []usbdev.Endpoint {
		return []usbdev.Endpoint{{Address: out, Kind: usbdev.EndpointBulk}, {Address: in, In: true, Kind: usbdev.EndpointBulk}}
	}
	withInterrupt := func(endpoints []usbdev.Endpoint, address int) []usbdev.Endpoint {
		return append(endpoints, usbdev.Endpoint{Address: address, In: true, Kind: usbdev.EndpointInterrupt})
	}
	// Descriptor layout read from a real EC25 (2c7c:0125) on macOS.
	return usbdev.DeviceInfo{
		Location: "1-1", Generation: "1", VendorID: 0x2c7c, ProductID: 0x0125,
		Manufacturer: "Android", Product: "Android",
		Interfaces: []usbdev.InterfaceInfo{
			{Number: 0, Class: 0xff, SubClass: 0xff, Protocol: 0xff, Endpoints: bulk(0x01, 0x81)},
			{Number: 1, Class: 0xff, Endpoints: withInterrupt(bulk(0x02, 0x82), 0x83)},
			{Number: 2, Class: 0xff, Endpoints: withInterrupt(bulk(0x03, 0x84), 0x85)},
			{Number: 3, Class: 0xff, Endpoints: withInterrupt(bulk(0x04, 0x86), 0x87)},
			{Number: 4, Class: 0xff, SubClass: 0xff, Protocol: 0xff, Endpoints: withInterrupt(bulk(0x05, 0x88), 0x89)},
		},
	}
}

func TestUSBDiscovererMapsEC25Composition(t *testing.T) {
	var filtered []bool
	discoverer := USBDiscoverer{Enumerate: func(filter func(usbdev.DeviceInfo) bool) ([]usbdev.DeviceInfo, error) {
		keyboard := usbdev.DeviceInfo{VendorID: 0x05ac, ProductID: 0x0342, Interfaces: []usbdev.InterfaceInfo{{Number: 0, Class: 3}}}
		filtered = append(filtered, filter(ec25USBInfo()), filter(keyboard))
		return []usbdev.DeviceInfo{ec25USBInfo()}, nil
	}}
	candidates, err := discoverer.Discover(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(filtered) != 2 || !filtered[0] || filtered[1] {
		t.Fatalf("filter results = %v, want modem accepted and keyboard rejected", filtered)
	}
	if len(candidates) != 1 {
		t.Fatalf("candidates = %+v", candidates)
	}
	candidate := candidates[0]
	if candidate.ATPort.OpenPath() != "usb:1-1:if2" || candidate.ATPort.Role != PortRoleAT {
		t.Fatalf("AT port = %+v", candidate.ATPort)
	}
	if candidate.QMIControl != "usb:1-1:if4" {
		t.Fatalf("QMI control = %q", candidate.QMIControl)
	}
	if candidate.NetworkInterface != usbDataInterfaceName("1-1") || !strings.HasPrefix(candidate.NetworkInterface, "utun") {
		t.Fatalf("network interface = %q", candidate.NetworkInterface)
	}
	if len(candidate.Ports) != 4 {
		t.Fatalf("ports = %+v, want if0-if3 without the QMI interface", candidate.Ports)
	}
	if candidate.Manufacturer != "Quectel" || candidate.Product != "Quectel EC20 / EC25" {
		t.Fatalf("identity = %q / %q", candidate.Manufacturer, candidate.Product)
	}
	if candidate.USBPath != "usb:1-1" || candidate.USBGeneration != "1" || candidate.ATProbeRequired {
		t.Fatalf("candidate = %+v", candidate)
	}
}

func TestUSBDiscovererProbesUnknownQMIModem(t *testing.T) {
	info := ec25USBInfo()
	info.VendorID, info.ProductID = 0x1199, 0x9071
	candidate, ok := candidateFromUSB(info)
	if !ok || candidate.QMIControl == "" || !candidate.HasATPort() {
		t.Fatalf("candidate = %+v ok=%v", candidate, ok)
	}
}

func TestUSBDiscovererDropsUnknownDeviceWithoutPorts(t *testing.T) {
	info := usbdev.DeviceInfo{Location: "2-3", VendorID: 0x1234, ProductID: 0x5678,
		Interfaces: []usbdev.InterfaceInfo{{Number: 0, Class: 0xff}}}
	if candidate, ok := candidateFromUSB(info); ok {
		t.Fatalf("unexpected candidate %+v", candidate)
	}
}
