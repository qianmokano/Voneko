//go:build darwin

package device

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/iniwex5/quectel-qmi-go/pkg/qmi"

	"vocat/internal/config"
	"vocat/internal/modem"
	"vocat/internal/netd"
	"vocat/internal/qmiproxy"
	"vocat/internal/tunbridge"
	"vocat/internal/usbdev"
)

// The macOS data path keeps the Linux WDS flow and replaces the kernel side
// (qmi_wwan + iproute2) with a userspace host link:
//
//   - voneko-netd creates the utun named by discovery, assigns the WDS runtime
//     address and installs an interface-scoped default route;
//   - a bridge moves raw-IP packets between the utun and the QMI interface's
//     bulk endpoints.
//
// Only sockets bound to the utun (IP_BOUND_IF, as the Export Proxy does) use
// the cellular link; the system default route is never touched. There is no
// DHCP on this path, so a call without WDS runtime settings fails closed.

const (
	qmiDataOpenTimeout   = 15 * time.Second
	qmiDataStatusTimeout = 12 * time.Second
	qmiDataStopTimeout   = 20 * time.Second
	qmiDataStartTimeout  = 60 * time.Second
	qmiDataEventTimeout  = 5 * time.Second
	qmiDataHostTimeout   = 20 * time.Second
)

const managerCommandCleanupTimeout = 15 * time.Second

type productionQMIDataSession struct {
	client                *qmi.Client
	wds                   *qmi.WDSService
	packetStatusEvents    chan struct{}
	packetStatusEventOnce sync.Once
}

func openQMIDataSession(ctx context.Context, controlDevice string) (qmiDataSession, error) {
	openContext, cancel := context.WithTimeout(ctx, qmiDataOpenTimeout)
	defer cancel()
	opts := qmi.DefaultClientOptions()
	opts.Logf = func(qmi.ClientLogLevel, string, ...any) {}
	client, err := qmiproxy.OpenClient(openContext, controlDevice, opts)
	if err != nil {
		return nil, fmt.Errorf("open QMI WDS transport: %w", err)
	}
	wds, err := qmi.NewWDSServiceWithContext(openContext, client)
	if err != nil {
		_ = client.Close()
		return nil, fmt.Errorf("allocate QMI WDS client: %w", err)
	}
	return &productionQMIDataSession{
		client:             client,
		wds:                wds,
		packetStatusEvents: make(chan struct{}, 1),
	}, nil
}

// enableQMIDataEvents is best-effort; the periodic NetworkStatus monitor
// stays authoritative.
func (manager *Manager) enableQMIDataEvents(ctx context.Context, state *managedDevice, deviceID string, session qmiDataSession) {
	source, ok := session.(qmiDataEventSource)
	if !ok {
		return
	}
	if ctx == nil {
		ctx = context.Background()
	}
	registrationContext, cancelRegistration := context.WithTimeout(ctx, qmiDataEventTimeout)
	err := source.RegisterPacketStatusEvents(registrationContext)
	cancelRegistration()
	if err != nil {
		if manager.logger != nil {
			manager.logger.Warn("QMI packet status event registration failed; periodic monitor remains active", "device_id", deviceID, "error", err)
		}
		return
	}
	events := source.PacketStatusEvents()
	if events == nil {
		return
	}
	if state.dataEventCancel != nil {
		state.dataEventCancel()
	}
	watchContext, cancelWatch := context.WithCancel(context.Background())
	state.dataEventCancel = cancelWatch
	go func() {
		for {
			select {
			case <-watchContext.Done():
				return
			case _, ok := <-events:
				manager.publishNetworkStatusEvent(deviceID)
				if !ok {
					return
				}
			}
		}
	}()
}

func disableQMIDataEvents(state *managedDevice) {
	if state == nil || state.dataEventCancel == nil {
		return
	}
	state.dataEventCancel()
	state.dataEventCancel = nil
}

func (session *productionQMIDataSession) Start(ctx context.Context, apn, username, password string, authType, ipFamily uint8) (uint32, error) {
	return session.wds.StartNetworkInterface(ctx, apn, username, password, authType, ipFamily)
}

func (session *productionQMIDataSession) Stop(ctx context.Context, handle uint32) error {
	return session.wds.StopNetworkInterface(ctx, handle)
}

func (session *productionQMIDataSession) StopAny(ctx context.Context, disableAutoconnect bool) error {
	return session.wds.StopAnyNetworkInterface(ctx, disableAutoconnect)
}

func (session *productionQMIDataSession) RegisterPacketStatusEvents(ctx context.Context) error {
	if session == nil || session.wds == nil || session.client == nil {
		return errors.New("QMI data session is closed")
	}
	if err := session.wds.RegisterEventReport(ctx); err != nil {
		return err
	}
	session.packetStatusEventOnce.Do(func() {
		go func() {
			defer close(session.packetStatusEvents)
			for event := range session.client.Events() {
				if event.Type != qmi.EventPacketServiceStatusChanged {
					continue
				}
				select {
				case session.packetStatusEvents <- struct{}{}:
				default:
				}
			}
		}()
	})
	return nil
}

func (session *productionQMIDataSession) PacketStatusEvents() <-chan struct{} {
	if session == nil {
		return nil
	}
	return session.packetStatusEvents
}

func (session *productionQMIDataSession) Connected(ctx context.Context) (bool, error) {
	status, err := session.wds.GetPacketServiceStatus(ctx)
	return status == qmi.StatusConnected || status == qmi.StatusSuspended, err
}

func (session *productionQMIDataSession) RawIP(ctx context.Context) (bool, error) {
	wda, err := qmi.NewWDAServiceWithContext(ctx, session.client)
	if err != nil {
		return false, err
	}
	defer wda.Close()
	format, err := wda.GetDataFormat(ctx)
	if err != nil {
		return false, err
	}
	return format.LinkProtocol == qmi.LinkProtocolIP, nil
}

func (session *productionQMIDataSession) SetRawIP(ctx context.Context) error {
	wda, err := qmi.NewWDAServiceWithContext(ctx, session.client)
	if err != nil {
		return err
	}
	defer wda.Close()
	return wda.SetDataFormat(ctx, qmi.DataFormat{
		LinkProtocol:      qmi.LinkProtocolIP,
		UlDataAggregation: uint32(qmi.DataFormatUlDataAggDisabled),
		DlDataAggregation: uint32(qmi.DataFormatDlDataAggDisabled),
	})
}

func (session *productionQMIDataSession) RuntimeIPv4(ctx context.Context) (qmiIPv4Settings, error) {
	settings, err := session.wds.GetRuntimeSettings(ctx, 4)
	if err != nil {
		return qmiIPv4Settings{}, err
	}
	address := settings.IPv4Address.To4()
	ones, bits := settings.IPv4Subnet.Size()
	if address == nil || address.IsUnspecified() || bits != 32 || ones < 0 {
		return qmiIPv4Settings{}, errors.New("QMI WDS returned no valid IPv4 address/subnet")
	}
	result := qmiIPv4Settings{Address: address.String(), Prefix: ones, MTU: settings.MTU}
	if gateway := settings.IPv4Gateway.To4(); gateway != nil && !gateway.IsUnspecified() {
		result.Gateway = gateway.String()
	}
	for _, server := range []net.IP{settings.IPv4DNS1, settings.IPv4DNS2} {
		if server = server.To4(); server != nil && !server.IsUnspecified() {
			result.DNS = append(result.DNS, server.String())
		}
	}
	return result, nil
}

func (session *productionQMIDataSession) Close() error {
	if session == nil {
		return nil
	}
	var closeErrors []error
	if session.wds != nil {
		closeErrors = append(closeErrors, session.wds.Close())
		session.wds = nil
	}
	if session.client != nil {
		closeErrors = append(closeErrors, session.client.Close())
		session.client = nil
	}
	return errors.Join(closeErrors...)
}

// NetworkStatus observes the live QMI call and the host link.
func (manager *Manager) NetworkStatus(ctx context.Context, id string) (NetworkStatus, error) {
	state, err := manager.lookup(id)
	if err != nil {
		return NetworkStatus{}, err
	}
	if !state.dataMu.TryLock() {
		return NetworkStatus{}, ErrDataOperationInProgress
	}
	defer state.dataMu.Unlock()
	if err := manager.validateActive(id, state); err != nil {
		return NetworkStatus{}, err
	}
	candidate := manager.candidateFor(state)

	// AT-only devices keep reporting through the AT branch so the watchdog
	// sees a disconnected session rather than an unavailable backend.
	if state.dataBackend == "at" || state.atHostSession != nil ||
		candidate.QMIControl == "" || candidate.NetworkInterface == "" {
		status := NetworkStatus{Backend: "at", Interface: candidate.NetworkInterface}
		session := state.atHostSession
		if session == nil {
			status.Detail = "no process-owned AT host data session"
			return status, nil
		}
		connected, detail, sessionErr := session.Status(ctx)
		if sessionErr != nil {
			return status, fmt.Errorf("query AT host data session: %w", sessionErr)
		}
		status.Connected = connected
		status.Detail = detail
		return status, nil
	}

	status := NetworkStatus{Backend: "qmi", Interface: candidate.NetworkInterface}
	if state.dataSession == nil || state.dataSessionControl != candidate.QMIControl {
		status.Detail = "no process-owned QMI data session"
		return status, nil
	}
	statusContext, cancel := context.WithTimeout(ctx, qmiDataStatusTimeout)
	connected, err := state.dataSession.Connected(statusContext)
	cancel()
	if err != nil {
		return status, fmt.Errorf("query QMI packet service status: %w", err)
	}
	if !connected {
		status.Detail = "QMI packet data session is disconnected"
		return status, nil
	}
	rawContext, cancelRaw := context.WithTimeout(ctx, qmiDataStatusTimeout)
	modemRaw, rawErr := state.dataSession.RawIP(rawContext)
	cancelRaw()
	if rawErr != nil {
		return status, fmt.Errorf("query QMI data format: %w", rawErr)
	}
	if err := validateQMIDataFormat(modemRaw); err != nil {
		status.Detail = err.Error()
		return status, nil
	}
	if err := qmiDataHostReady(state); err != nil {
		status.Detail = err.Error()
		return status, nil
	}
	status.Connected = true
	status.Detail = "QMI packet data session and host route are ready"
	return status, nil
}

// The bridge carries bare IP packets, so the modem must use Raw-IP framing.
func validateQMIDataFormat(modemRaw bool) error {
	if !modemRaw {
		return errors.New("modem QMI data format is not Raw-IP")
	}
	return nil
}

// prepareQMIDataFormat switches the modem to Raw-IP. A live host link is
// removed first: changing the framing under a running bridge would hand the
// host malformed packets.
func prepareQMIDataFormat(ctx context.Context, state *managedDevice, session qmiDataSession) error {
	formatContext, cancelFormat := context.WithTimeout(ctx, qmiDataStatusTimeout)
	modemRaw, err := session.RawIP(formatContext)
	cancelFormat()
	if err != nil {
		return fmt.Errorf("query modem QMI data format: %w", err)
	}
	if modemRaw {
		return nil
	}
	closeQMIDataHost(state)
	setContext, cancelSet := context.WithTimeout(ctx, qmiDataStatusTimeout)
	err = session.SetRawIP(setContext)
	cancelSet()
	if err != nil {
		return fmt.Errorf("set modem QMI data format to Raw-IP: %w", err)
	}
	verifyContext, cancelVerify := context.WithTimeout(ctx, qmiDataStatusTimeout)
	modemRaw, err = session.RawIP(verifyContext)
	cancelVerify()
	if err != nil {
		return fmt.Errorf("modem QMI Raw-IP verification failed: %w", err)
	}
	return validateQMIDataFormat(modemRaw)
}

func qmiDataHostReady(state *managedDevice) error {
	if state.dataHost == nil {
		return errors.New("cellular host link is not running")
	}
	return state.dataHost.Ready()
}

func closeQMIDataHost(state *managedDevice) {
	if state == nil || state.dataHost == nil {
		return
	}
	_ = state.dataHost.Close()
	state.dataHost = nil
}

// invalidateQMINetworkSession runs right before a radio/SIM reset: drop the
// host path and forget the WDS owner without a modem transaction.
func invalidateQMINetworkSession(state *managedDevice, _ modem.Candidate) {
	if state == nil {
		return
	}
	closeQMIDataHost(state)
	disableQMIDataEvents(state)
	if state.dataSession == nil {
		return
	}
	_ = state.dataSession.Close()
	state.dataSession = nil
	state.dataSessionHandle = 0
	state.dataSessionControl = ""
}

func stoppedQMIDataError(err error) bool {
	if err == nil {
		return true
	}
	var outOfCall *qmi.OutOfCallError
	if errors.As(err, &outOfCall) {
		return true
	}
	protocolError := qmi.GetQMIError(err)
	if protocolError == nil {
		return false
	}
	switch protocolError.ErrorCode {
	case qmi.QMIErrInvalidID, qmi.QMIErrNoEffect, qmi.QMIErrOutOfCall:
		return true
	default:
		return false
	}
}

func qmiDataIPFamily(ipVersion string) uint8 {
	if ipVersion == "IPV6" {
		return 6
	}
	return 4
}

func closeQMIDataSession(state *managedDevice) {
	disableQMIDataEvents(state)
	if state.dataSession != nil {
		_ = state.dataSession.Close()
	}
	state.dataSession = nil
	state.dataSessionHandle = 0
	state.dataSessionControl = ""
}

func rollbackQMIDataHost(state *managedDevice) {
	rollbackContext, cancel := context.WithTimeout(context.Background(), managerCommandCleanupTimeout)
	defer cancel()
	closeQMIDataHost(state)
	if state.dataSession != nil {
		_ = state.dataSession.Stop(rollbackContext, state.dataSessionHandle)
	}
	closeQMIDataSession(state)
}

func (manager *Manager) stopQMIDataSession(ctx context.Context, state *managedDevice, candidate modem.Candidate) error {
	closeQMIDataHost(state)
	if state.dataSession != nil && state.dataSessionControl == candidate.QMIControl {
		stopContext, cancel := context.WithTimeout(ctx, qmiDataStopTimeout)
		err := state.dataSession.Stop(stopContext, state.dataSessionHandle)
		cancel()
		closeQMIDataSession(state)
		if stoppedQMIDataError(err) {
			return nil
		}
		return err
	}
	closeQMIDataSession(state)
	openContext, cancelOpen := context.WithTimeout(ctx, qmiDataOpenTimeout)
	session, err := manager.qmiDataOpener(openContext, candidate.QMIControl)
	cancelOpen()
	if err != nil {
		return err
	}
	defer session.Close()
	stopContext, cancelStop := context.WithTimeout(ctx, qmiDataStopTimeout)
	err = session.StopAny(stopContext, true)
	cancelStop()
	if stoppedQMIDataError(err) {
		return nil
	}
	return err
}

func (manager *Manager) setQMINetwork(
	ctx context.Context,
	state *managedDevice,
	candidate modem.Candidate,
	enabled bool,
	apn string,
	ipVersion string,
	username string,
	password string,
	authentication string,
) (NetworkResult, error) {
	// Disabling is fail-closed: the host path goes before the modem is asked
	// to release WDS.
	if !enabled {
		if err := manager.stopQMIDataSession(ctx, state, candidate); err != nil {
			return NetworkResult{}, fmt.Errorf("stop QMI data session: %w", err)
		}
		return NetworkResult{
			Enabled: false, Backend: "qmi", Interface: candidate.NetworkInterface,
			ControlDevice: candidate.QMIControl, APN: apn, IPVersion: ipVersion,
			Detail: "packet data session stopped",
		}, nil
	}

	if state.dataSession != nil && state.dataSessionControl == candidate.QMIControl {
		if formatErr := prepareQMIDataFormat(ctx, state, state.dataSession); formatErr != nil {
			rollbackQMIDataHost(state)
			return NetworkResult{}, fmt.Errorf("prepare QMI data format: %w", formatErr)
		}
		statusContext, cancel := context.WithTimeout(ctx, qmiDataStatusTimeout)
		connected, statusErr := state.dataSession.Connected(statusContext)
		cancel()
		if statusErr == nil && connected {
			if state.dataHost != nil && state.dataHost.Ready() == nil {
				return NetworkResult{
					Enabled: true, Backend: "qmi", Interface: candidate.NetworkInterface,
					ControlDevice: candidate.QMIControl, APN: apn, IPVersion: ipVersion,
					Detail: "packet data session already connected",
				}, nil
			}
			return manager.configureQMIDataHost(ctx, state, candidate, apn, ipVersion, "packet data session already connected")
		}
		closeQMIDataHost(state)
		closeQMIDataSession(state)
	}
	closeQMIDataHost(state)

	// A process restart loses the old WDS handle; StopAny reclaims it on the
	// modem side.
	openContext, cancelOpen := context.WithTimeout(ctx, qmiDataOpenTimeout)
	session, err := manager.qmiDataOpener(openContext, candidate.QMIControl)
	cancelOpen()
	if err != nil {
		return NetworkResult{}, fmt.Errorf("open QMI data session: %w", err)
	}
	manager.enableQMIDataEvents(ctx, state, candidate.ID, session)
	stopContext, cancelStop := context.WithTimeout(ctx, qmiDataStopTimeout)
	stopErr := session.StopAny(stopContext, true)
	cancelStop()
	if !stoppedQMIDataError(stopErr) {
		disableQMIDataEvents(state)
		_ = session.Close()
		return NetworkResult{}, fmt.Errorf("reclaim stale QMI data session: %w", stopErr)
	}
	if formatErr := prepareQMIDataFormat(ctx, state, session); formatErr != nil {
		disableQMIDataEvents(state)
		_ = session.Close()
		return NetworkResult{}, fmt.Errorf("prepare QMI data format: %w", formatErr)
	}
	authType := map[string]uint8{"NONE": 0, "PAP": 1, "CHAP": 2, "PAP_OR_CHAP": 3}[authentication]
	startContext, cancelStart := context.WithTimeout(ctx, qmiDataStartTimeout)
	handle, err := session.Start(startContext, apn, username, password, authType, qmiDataIPFamily(ipVersion))
	cancelStart()
	if err != nil {
		disableQMIDataEvents(state)
		_ = session.Close()
		return NetworkResult{}, fmt.Errorf("start QMI data session: %w", err)
	}
	state.dataSession = session
	state.dataSessionHandle = handle
	state.dataSessionControl = candidate.QMIControl
	return manager.configureQMIDataHost(ctx, state, candidate, apn, ipVersion, fmt.Sprintf("packet data handle %d", handle))
}

func (manager *Manager) configureQMIDataHost(ctx context.Context, state *managedDevice, candidate modem.Candidate, apn, ipVersion, detail string) (NetworkResult, error) {
	closeQMIDataHost(state)
	runtimeContext, cancelRuntime := context.WithTimeout(ctx, qmiDataStatusTimeout)
	settings, err := state.dataSession.RuntimeIPv4(runtimeContext)
	cancelRuntime()
	if err != nil {
		rollbackQMIDataHost(state)
		return NetworkResult{}, fmt.Errorf("%w: QMI session started but WDS runtime settings are unavailable: %v", ErrDataBackendUnavailable, err)
	}
	hostContext, cancelHost := context.WithTimeout(ctx, qmiDataHostTimeout)
	deviceID := candidate.ID
	link, err := openDataHostLink(hostContext, candidate, settings, func() {
		manager.publishNetworkStatusEvent(deviceID)
	})
	cancelHost()
	if err != nil {
		rollbackQMIDataHost(state)
		return NetworkResult{}, fmt.Errorf("QMI session started but host link setup failed: %w", err)
	}
	state.dataHost = link
	return NetworkResult{
		Enabled: true, Backend: "qmi", Interface: candidate.NetworkInterface,
		ControlDevice: candidate.QMIControl, APN: apn, IPVersion: ipVersion,
		Detail: strings.TrimSpace(fmt.Sprintf("%s\nIPv4 %s/%d via %s, scoped default route, DNS %s",
			detail, settings.Address, settings.Prefix, candidate.NetworkInterface, strings.Join(settings.DNS, " "))),
	}, nil
}

// openDataHostLink is replaced in tests.
var openDataHostLink = openUTUNDataHost

type utunDataHost struct {
	helper  *netd.Client
	name    string
	bridge  *tunbridge.Bridge
	dnsPath string
	stop    chan struct{}
	once    sync.Once
}

func utunUnit(name string) (int, error) {
	if !netd.ValidUTUNName(name) {
		return 0, fmt.Errorf("cellular interface %q is not a utun", name)
	}
	unit, err := strconv.Atoi(strings.TrimPrefix(name, "utun"))
	if err != nil || unit < netd.MinUTUNUnit || unit > netd.MaxUTUNUnit {
		return 0, fmt.Errorf("cellular interface %q is outside the Voneko utun range", name)
	}
	return unit, nil
}

func utunPeer(settings qmiIPv4Settings) string {
	if settings.Gateway != "" && settings.Gateway != settings.Address {
		return settings.Gateway
	}
	return settings.Address
}

func utunMTU(mtu int) int {
	if mtu < netd.MinMTU || mtu > netd.MaxMTU {
		return 0
	}
	return mtu
}

func openUTUNDataHost(ctx context.Context, candidate modem.Candidate, settings qmiIPv4Settings, onFailure func()) (dataHostLink, error) {
	unit, err := utunUnit(candidate.NetworkInterface)
	if err != nil {
		return nil, err
	}
	helper, err := netd.Dial(ctx, netd.SocketPath())
	if err != nil {
		return nil, netd.Explain(err)
	}
	file, name, err := helper.OpenUTUN(ctx, unit)
	if err != nil {
		_ = helper.Close()
		return nil, err
	}
	if name != candidate.NetworkInterface {
		_ = file.Close()
		_ = helper.Close()
		return nil, fmt.Errorf("helper created %s, expected %s", name, candidate.NetworkInterface)
	}
	pipe, err := usbdev.OpenPacketPipe(candidate.QMIControl)
	if err != nil {
		_ = file.Close()
		_ = helper.Close()
		return nil, fmt.Errorf("open modem data endpoints: %w", err)
	}
	host := &utunDataHost{helper: helper, name: name, bridge: tunbridge.Start(file, pipe), stop: make(chan struct{})}
	fail := func(err error) (dataHostLink, error) {
		_ = host.Close()
		return nil, err
	}
	if err := helper.ConfigureIPv4(ctx, name, settings.Address, utunPeer(settings), utunMTU(settings.MTU)); err != nil {
		return fail(err)
	}
	if err := helper.AddScopedDefault(ctx, name); err != nil {
		return fail(err)
	}
	dnsPath, err := writeCellularDNS(name, settings.DNS)
	if err != nil {
		return fail(err)
	}
	host.dnsPath = dnsPath
	go host.watch(onFailure)
	return host, nil
}

// watch reports a link that stops working on its own. When voneko-netd goes
// away it takes the scoped route with it, although the utun stays up.
func (host *utunDataHost) watch(onFailure func()) {
	select {
	case <-host.bridge.Done():
		if host.bridge.Err() == nil {
			return
		}
	case <-host.helper.Done():
	case <-host.stop:
		return
	}
	select {
	case <-host.stop:
		// Close ends the bridge and the helper connection too.
	default:
		if onFailure != nil {
			onFailure()
		}
	}
}

func (host *utunDataHost) Ready() error {
	select {
	case <-host.helper.Done():
		return errors.New("voneko-netd disconnected; the cellular route is gone")
	default:
	}
	select {
	case <-host.bridge.Done():
		if err := host.bridge.Err(); err != nil {
			return fmt.Errorf("cellular packet bridge stopped: %w", err)
		}
		return errors.New("cellular packet bridge stopped")
	default:
	}
	iface, err := net.InterfaceByName(host.name)
	if err != nil {
		return fmt.Errorf("cellular interface is unavailable: %w", err)
	}
	if iface.Flags&net.FlagUp == 0 {
		return errors.New("cellular interface is down")
	}
	addresses, err := iface.Addrs()
	if err != nil {
		return fmt.Errorf("read cellular interface addresses: %w", err)
	}
	for _, value := range addresses {
		if prefix, ok := value.(*net.IPNet); ok && prefix.IP.To4() != nil && !prefix.IP.IsUnspecified() {
			return nil
		}
	}
	return errors.New("cellular interface has no IPv4 address")
}

// Close stops the bridge (closing the utun destroys the interface and its
// routes), then drops the helper connection, which removes anything left.
func (host *utunDataHost) Close() error {
	host.once.Do(func() {
		close(host.stop)
		_ = host.bridge.Close()
		_ = host.helper.Close()
		if host.dnsPath != "" {
			_ = os.Remove(host.dnsPath)
		}
	})
	return nil
}

// cellularDNSPath matches the Export Proxy's resolver lookup.
func cellularDNSPath(networkInterface string) string {
	return filepath.Join(config.DataDir(), "run", "cellular-"+networkInterface+".dns")
}

func writeCellularDNS(networkInterface string, servers []string) (string, error) {
	if !netd.ValidUTUNName(networkInterface) {
		return "", fmt.Errorf("invalid cellular interface %q", networkInterface)
	}
	path := cellularDNSPath(networkInterface)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return "", err
	}
	var content strings.Builder
	for _, server := range servers {
		if ip := net.ParseIP(strings.TrimSpace(server)); ip != nil {
			content.WriteString(ip.String())
			content.WriteByte('\n')
		}
	}
	temporary, err := os.CreateTemp(filepath.Dir(path), ".cellular-dns-*")
	if err != nil {
		return "", err
	}
	_, writeErr := temporary.WriteString(content.String())
	closeErr := temporary.Close()
	if err := errors.Join(writeErr, closeErr); err != nil {
		_ = os.Remove(temporary.Name())
		return "", err
	}
	if err := os.Rename(temporary.Name(), path); err != nil {
		_ = os.Remove(temporary.Name())
		return "", err
	}
	return path, nil
}
