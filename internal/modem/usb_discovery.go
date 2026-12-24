package modem

import (
	"context"
	"fmt"
	"hash/fnv"
	"sort"
	"strconv"

	"vocat/internal/usbdev"
)

// USBEnumerator lists USB devices; filter selects which devices are opened to
// read their string descriptors.
type USBEnumerator func(filter func(usbdev.DeviceInfo) bool) ([]usbdev.DeviceInfo, error)

// USBDiscoverer finds modems by their USB interface layout, for platforms
// where Voneko drives the modem through libusb instead of kernel tty/cdc-wdm
// nodes (macOS). AT ports and the QMI control channel are addressed with
// usbdev interface paths ("usb:<location>:if<N>").
type USBDiscoverer struct {
	Enumerate USBEnumerator
}

// usbModemFilter accepts devices worth opening: any device with a Qualcomm
// QMI-shaped interface (vendor neutral, the libusb equivalent of the Linux
// qmi_wwan binding gate) plus the known modem families that ship serial-only
// or RNDIS/ECM compositions.
func usbModemFilter(info usbdev.DeviceInfo) bool {
	for _, item := range info.Interfaces {
		if item.LooksLikeQMI() {
			return true
		}
	}
	return knownUSBModemWithoutQMI(info)
}

func knownUSBModemWithoutQMI(info usbdev.DeviceInfo) bool {
	vendorID, productID := usbdev.HexID(info.VendorID), usbdev.HexID(info.ProductID)
	return IsDJI4GUSB(vendorID, productID) ||
		IsQuectelUSBModem(vendorID) ||
		ChipsetForUSB(vendorID, productID) == ChipsetZXIC ||
		IsML307(Candidate{VendorID: vendorID, ProductID: productID})
}

func (discoverer USBDiscoverer) Discover(ctx context.Context) ([]Candidate, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if discoverer.Enumerate == nil {
		return nil, ErrUnsupportedPlatform
	}
	devices, err := discoverer.Enumerate(usbModemFilter)
	if err != nil {
		return nil, fmt.Errorf("discover USB modems: %w", err)
	}
	result := make([]Candidate, 0, len(devices))
	for _, info := range devices {
		if candidate, ok := candidateFromUSB(info); ok {
			result = append(result, candidate)
		}
	}
	sort.Slice(result, func(i, j int) bool { return result[i].ID < result[j].ID })
	return result, nil
}

// Data utun units span 100-899, stable per USB location so a reconnected
// modem keeps its interface name (and Export Proxy bindings).
const (
	usbDataUnitBase  = 100
	usbDataUnitRange = 800
)

func usbDataInterfaceName(location string) string {
	hash := fnv.New32a()
	_, _ = hash.Write([]byte(location))
	return "utun" + strconv.Itoa(usbDataUnitBase+int(hash.Sum32()%usbDataUnitRange))
}

func candidateFromUSB(info usbdev.DeviceInfo) (Candidate, bool) {
	vendorID, productID := usbdev.HexID(info.VendorID), usbdev.HexID(info.ProductID)
	manufacturer, product := normalizeUSBIdentity(vendorID, productID, info.Manufacturer, info.Product)
	candidate := Candidate{
		ID:            candidateID(vendorID, productID, info.SerialNumber, info.Location),
		VendorID:      vendorID,
		ProductID:     productID,
		Manufacturer:  manufacturer,
		Product:       product,
		SerialNumber:  info.SerialNumber,
		USBPath:       usbdev.PathPrefix + info.Location,
		USBGeneration: info.Generation,
	}

	hasQMI := false
	for _, item := range info.Interfaces {
		if item.LooksLikeQMI() {
			if !hasQMI {
				candidate.QMIControl = usbdev.Path(info.Location, item.Number)
				if item.HasBulkPair() {
					// The QMI interface's bulk pair carries raw-IP data, which
					// the data path bridges to this utun.
					candidate.NetworkInterface = usbDataInterfaceName(info.Location)
				}
				hasQMI = true
			}
			continue
		}
		if !item.IsVendorSpecific() || !item.HasBulkPair() {
			continue
		}
		name := "if" + strconv.Itoa(item.Number)
		candidate.Ports = append(candidate.Ports, Port{
			Path:            usbdev.Path(info.Location, item.Number),
			Name:            name,
			InterfaceNumber: item.Number,
			Role:            quecPortRole(item.Number, name),
		})
	}
	sort.Slice(candidate.Ports, func(i, j int) bool {
		return candidate.Ports[i].InterfaceNumber < candidate.Ports[j].InterfaceNumber
	})

	known := knownUSBModemWithoutQMI(info)
	if atInterface, ok := ml307ATInterface(candidate); ok {
		for index := range candidate.Ports {
			port := &candidate.Ports[index]
			port.Role = PortRoleUnknown
			if port.InterfaceNumber == atInterface {
				port.Role = PortRoleAT
				candidate.ATPort = *port
			}
		}
	} else {
		assignQuectelPortRoles(candidate.Ports)
		candidate.ATPort = selectATPort(candidate.Ports)
	}
	if !candidate.HasATPort() {
		candidate.DiscoveryIssue = "at_port_missing"
		if !hasQMI && !known {
			return Candidate{}, false
		}
	}
	candidate.ATProbeRequired = !hasQMI && !known && len(candidate.Ports) > 0
	return candidate, true
}
