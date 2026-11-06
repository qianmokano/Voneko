//go:build darwin

package usbdev

import (
	"errors"
	"fmt"
	"sort"
	"strconv"
	"sync"
	"time"

	"github.com/google/gousb"
)

// ErrNotPresent is returned when no device is attached at a location.
var ErrNotPresent = errors.New("usbdev: no USB device at that location")

const controlTimeout = 2 * time.Second

var (
	contextOnce sync.Once
	usbContext  *gousb.Context

	registryMu sync.Mutex
	registry   = map[string]*device{}
)

// device is one opened USB device shared by every claimed interface on it.
type device struct {
	location   string
	generation string
	dev        *gousb.Device
	cfg        *gousb.Config
	info       DeviceInfo
	claims     map[int]*claim
	// controlMu serializes control transfers so a call can briefly use a
	// shorter timeout (gousb keeps the timeout on the shared device).
	controlMu sync.Mutex
}

type claim struct {
	intf *gousb.Interface
	refs int
}

func libusbContext() *gousb.Context {
	contextOnce.Do(func() { usbContext = gousb.NewContext() })
	return usbContext
}

func describe(desc *gousb.DeviceDesc) DeviceInfo {
	info := DeviceInfo{
		Location:   Location(desc.Bus, desc.Path),
		Generation: strconv.Itoa(desc.Address),
		VendorID:   uint16(desc.Vendor),
		ProductID:  uint16(desc.Product),
	}
	config, ok := defaultConfig(desc)
	if !ok {
		return info
	}
	for _, intf := range config.Interfaces {
		if len(intf.AltSettings) == 0 {
			continue
		}
		setting := intf.AltSettings[0]
		item := InterfaceInfo{
			Number:   intf.Number,
			Class:    int(setting.Class),
			SubClass: int(setting.SubClass),
			Protocol: int(setting.Protocol),
		}
		for _, endpoint := range setting.Endpoints {
			kind := EndpointOther
			switch endpoint.TransferType {
			case gousb.TransferTypeBulk:
				kind = EndpointBulk
			case gousb.TransferTypeInterrupt:
				kind = EndpointInterrupt
			}
			item.Endpoints = append(item.Endpoints, Endpoint{
				Address:       int(endpoint.Address),
				In:            endpoint.Direction == gousb.EndpointDirectionIn,
				Kind:          kind,
				MaxPacketSize: endpoint.MaxPacketSize,
			})
		}
		sort.Slice(item.Endpoints, func(i, j int) bool { return item.Endpoints[i].Address < item.Endpoints[j].Address })
		info.Interfaces = append(info.Interfaces, item)
	}
	sort.Slice(info.Interfaces, func(i, j int) bool { return info.Interfaces[i].Number < info.Interfaces[j].Number })
	return info
}

// defaultConfig returns the lowest-numbered configuration. Modems ship a
// single configuration; the composition is selected in firmware.
func defaultConfig(desc *gousb.DeviceDesc) (gousb.ConfigDesc, bool) {
	numbers := make([]int, 0, len(desc.Configs))
	for number := range desc.Configs {
		numbers = append(numbers, number)
	}
	if len(numbers) == 0 {
		return gousb.ConfigDesc{}, false
	}
	sort.Ints(numbers)
	return desc.Configs[numbers[0]], true
}

func readStrings(dev *gousb.Device, info *DeviceInfo) {
	if value, err := dev.Manufacturer(); err == nil {
		info.Manufacturer = value
	}
	if value, err := dev.Product(); err == nil {
		info.Product = value
	}
	if value, err := dev.SerialNumber(); err == nil {
		info.SerialNumber = value
	}
}

// Enumerate lists attached USB devices accepted by filter, with their string
// descriptors and interface layout. filter sees the descriptor-only view
// (no strings) and decides which devices are opened to read their strings.
// A nil filter accepts every device.
func Enumerate(filter func(DeviceInfo) bool) ([]DeviceInfo, error) {
	registryMu.Lock()
	defer registryMu.Unlock()

	var result []DeviceInfo
	devices, err := libusbContext().OpenDevices(func(desc *gousb.DeviceDesc) bool {
		info := describe(desc)
		if filter != nil && !filter(info) {
			return false
		}
		if cached := registry[info.Location]; cached != nil && cached.generation == info.Generation {
			// Already open: reuse its strings instead of opening a second handle.
			result = append(result, cached.info)
			return false
		}
		return true
	})
	for _, dev := range devices {
		info := describe(dev.Desc)
		readStrings(dev, &info)
		_ = dev.Close()
		result = append(result, info)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Location < result[j].Location })
	if err != nil && len(result) == 0 {
		return nil, fmt.Errorf("usbdev: enumerate: %w", err)
	}
	return result, nil
}

// openDevice returns the shared device at location, opening it if needed.
// registryMu must be held.
func openDevice(location string) (*device, error) {
	var current *gousb.DeviceDesc
	devices, err := libusbContext().OpenDevices(func(desc *gousb.DeviceDesc) bool {
		if Location(desc.Bus, desc.Path) != location {
			return false
		}
		copied := *desc
		current = &copied
		cached := registry[location]
		return cached == nil || cached.generation != strconv.Itoa(desc.Address)
	})
	if current == nil {
		for _, dev := range devices {
			_ = dev.Close()
		}
		if err != nil {
			return nil, fmt.Errorf("usbdev: open %s: %w", location, err)
		}
		return nil, fmt.Errorf("%w: %s", ErrNotPresent, location)
	}
	if cached := registry[location]; cached != nil && cached.generation == strconv.Itoa(current.Address) {
		return cached, nil
	}
	if len(devices) == 0 {
		return nil, fmt.Errorf("usbdev: open %s: %v", location, err)
	}
	for _, extra := range devices[1:] {
		_ = extra.Close()
	}
	dev := devices[0]
	dev.ControlTimeout = controlTimeout
	info := describe(dev.Desc)
	readStrings(dev, &info)
	config, ok := defaultConfig(dev.Desc)
	if !ok {
		_ = dev.Close()
		return nil, fmt.Errorf("usbdev: %s has no configuration", location)
	}
	cfg, err := dev.Config(config.Number)
	if err != nil {
		_ = dev.Close()
		return nil, fmt.Errorf("usbdev: configure %s: %w", location, err)
	}
	// A previous registry entry for this location belongs to an earlier
	// enumeration; its holders keep their (dead) handles until they close.
	shared := &device{
		location:   location,
		generation: info.Generation,
		dev:        dev,
		cfg:        cfg,
		info:       info,
		claims:     map[int]*claim{},
	}
	registry[location] = shared
	return shared, nil
}

// Interface is a claimed USB interface. Several Interface values may share one
// claim (the QMI control channel and the raw-IP data path use the same
// interface); the interface is released when the last one closes.
type Interface struct {
	device *device
	info   InterfaceInfo
	path   string
	once   sync.Once
}

// Claim opens the device behind path and claims its interface.
func Claim(path string) (*Interface, error) {
	location, number, err := ParsePath(path)
	if err != nil {
		return nil, err
	}
	registryMu.Lock()
	defer registryMu.Unlock()
	shared, err := openDevice(location)
	if err != nil {
		return nil, err
	}
	info, ok := shared.info.Interface(number)
	if !ok {
		shared.releaseIfUnused()
		return nil, fmt.Errorf("usbdev: %s has no interface %d", location, number)
	}
	existing := shared.claims[number]
	if existing == nil {
		intf, err := shared.cfg.Interface(number, 0)
		if err != nil {
			shared.releaseIfUnused()
			return nil, fmt.Errorf("usbdev: claim %s: %w", path, err)
		}
		existing = &claim{intf: intf}
		shared.claims[number] = existing
	}
	existing.refs++
	return &Interface{device: shared, info: info, path: path}, nil
}

// releaseIfUnused closes the device when nothing is claimed. registryMu must
// be held.
func (shared *device) releaseIfUnused() {
	if len(shared.claims) > 0 {
		return
	}
	_ = shared.cfg.Close()
	_ = shared.dev.Close()
	if registry[shared.location] == shared {
		delete(registry, shared.location)
	}
}

// Path returns the interface path this handle was claimed with.
func (intf *Interface) Path() string { return intf.path }

// Info describes the claimed interface.
func (intf *Interface) Info() InterfaceInfo { return intf.info }

// Device describes the device the interface belongs to.
func (intf *Interface) Device() DeviceInfo { return intf.device.info }

// Close releases this handle; the claim ends with the last handle.
func (intf *Interface) Close() error {
	intf.once.Do(func() {
		registryMu.Lock()
		defer registryMu.Unlock()
		item := intf.device.claims[intf.info.Number]
		if item == nil {
			return
		}
		item.refs--
		if item.refs > 0 {
			return
		}
		item.intf.Close()
		delete(intf.device.claims, intf.info.Number)
		intf.device.releaseIfUnused()
	})
	return nil
}

// ClassControlOut issues a class-specific host-to-interface control request
// (bmRequestType 0x21) addressed to this interface.
func (intf *Interface) ClassControlOut(request uint8, value uint16, data []byte) (int, error) {
	return intf.control(0x21, request, value, data, 0)
}

// ClassControlIn issues a class-specific interface-to-host control request
// (bmRequestType 0xA1) addressed to this interface.
func (intf *Interface) ClassControlIn(request uint8, value uint16, data []byte) (int, error) {
	return intf.control(0xA1, request, value, data, 0)
}

// ClassControlInTimeout is ClassControlIn with a one-off timeout, for probing
// requests the device NAKs while it has nothing to return.
func (intf *Interface) ClassControlInTimeout(request uint8, value uint16, data []byte, timeout time.Duration) (int, error) {
	return intf.control(0xA1, request, value, data, timeout)
}

func (intf *Interface) control(requestType, request uint8, value uint16, data []byte, timeout time.Duration) (int, error) {
	shared := intf.device
	shared.controlMu.Lock()
	defer shared.controlMu.Unlock()
	if timeout > 0 {
		shared.dev.ControlTimeout = timeout
		defer func() { shared.dev.ControlTimeout = controlTimeout }()
	}
	return shared.dev.Control(requestType, request, value, uint16(intf.info.Number), data)
}

func (intf *Interface) claimed() (*gousb.Interface, error) {
	registryMu.Lock()
	defer registryMu.Unlock()
	item := intf.device.claims[intf.info.Number]
	if item == nil {
		return nil, fmt.Errorf("usbdev: %s is closed", intf.path)
	}
	return item.intf, nil
}

// InEndpoint opens an IN endpoint (bulk or interrupt) by address.
func (intf *Interface) InEndpoint(address int) (*gousb.InEndpoint, error) {
	claimed, err := intf.claimed()
	if err != nil {
		return nil, err
	}
	return claimed.InEndpoint(address & 0x0f)
}

// OutEndpoint opens an OUT endpoint by address.
func (intf *Interface) OutEndpoint(address int) (*gousb.OutEndpoint, error) {
	claimed, err := intf.claimed()
	if err != nil {
		return nil, err
	}
	return claimed.OutEndpoint(address & 0x0f)
}
