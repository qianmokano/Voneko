//go:build darwin

package netd

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

const (
	utunControlName = "com.apple.net.utun_control"
	// UTUN_OPT_IFNAME from <net/if_utun.h>.
	utunOptIfname = 2
	// SYSPROTO_CONTROL from <sys/sys_domain.h>.
	sysprotoControl = 2
	// LOCAL_PEERCRED from <sys/un.h>; SOL_LOCAL is 0.
	solLocal      = 0
	localPeerCred = 0x001
	commandTimout = 10 * time.Second
)

// DarwinSystem creates utun interfaces through the kernel control socket and
// configures them with ifconfig and route. It must run as root.
type DarwinSystem struct{}

// OpenUTUN creates utun<unit>.
func (DarwinSystem) OpenUTUN(unit int) (*os.File, string, error) {
	fd, err := unix.Socket(unix.AF_SYSTEM, unix.SOCK_DGRAM, unix.AF_SYS_CONTROL)
	if err != nil {
		return nil, "", fmt.Errorf("create utun control socket: %w", err)
	}
	info := &unix.CtlInfo{}
	copy(info.Name[:], utunControlName)
	if err := unix.IoctlCtlInfo(fd, info); err != nil {
		_ = unix.Close(fd)
		return nil, "", fmt.Errorf("resolve %s: %w", utunControlName, err)
	}
	// sc_unit N+1 requests interface utunN.
	if err := unix.Connect(fd, &unix.SockaddrCtl{ID: info.Id, Unit: uint32(unit) + 1}); err != nil {
		_ = unix.Close(fd)
		return nil, "", fmt.Errorf("create utun%d: %w", unit, err)
	}
	name, err := unix.GetsockoptString(fd, sysprotoControl, utunOptIfname)
	if err != nil {
		_ = unix.Close(fd)
		return nil, "", fmt.Errorf("read utun name: %w", err)
	}
	name = strings.TrimRight(name, "\x00")
	if !ValidUTUNName(name) {
		_ = unix.Close(fd)
		return nil, "", fmt.Errorf("unexpected utun name %q", name)
	}
	unix.CloseOnExec(fd)
	return os.NewFile(uintptr(fd), name), name, nil
}

func run(name string, args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), commandTimout)
	defer cancel()
	output, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(string(output)))
	}
	return nil
}

// ConfigureIPv4 sets a point-to-point address (/32) and brings the link up.
func (DarwinSystem) ConfigureIPv4(iface, address, peer string, mtu int) error {
	args := []string{iface, "inet", address, peer, "netmask", "255.255.255.255"}
	if mtu > 0 {
		args = append(args, "mtu", strconv.Itoa(mtu))
	}
	args = append(args, "up")
	return run("/sbin/ifconfig", args...)
}

// AddScopedDefault installs "default -interface iface" scoped to iface. Only
// sockets bound to iface (IP_BOUND_IF) see it; the primary default route is
// unchanged.
func (DarwinSystem) AddScopedDefault(iface string) error {
	_ = run("/sbin/route", "-n", "delete", "-inet", "-ifscope", iface, "default")
	return run("/sbin/route", "-n", "add", "-inet", "-ifscope", iface, "default", "-interface", iface)
}

// RemoveScopedDefault deletes the scoped default route. It fails harmlessly
// when the interface is already gone.
func (DarwinSystem) RemoveScopedDefault(iface string) error {
	return run("/sbin/route", "-n", "delete", "-inet", "-ifscope", iface, "default")
}

// PeerCredentialUID reads the connecting process's effective UID with
// LOCAL_PEERCRED.
func PeerCredentialUID(conn *net.UnixConn) (uint32, error) {
	raw, err := conn.SyscallConn()
	if err != nil {
		return 0, err
	}
	var uid uint32
	var credErr error
	err = raw.Control(func(fd uintptr) {
		cred, err := unix.GetsockoptXucred(int(fd), solLocal, localPeerCred)
		if err != nil {
			credErr = err
			return
		}
		uid = cred.Uid
	})
	if err != nil {
		return 0, err
	}
	return uid, credErr
}

// Listen creates the helper socket at path: world-connectable (mode 0666) so
// the console user's daemon can reach it, with every connection authorised by
// its peer UID.
func Listen(path string) (*net.UnixListener, error) {
	if info, err := os.Lstat(path); err == nil {
		if info.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("%s exists and is not a socket", path)
		}
		if conn, dialErr := net.Dial("unix", path); dialErr == nil {
			_ = conn.Close()
			return nil, fmt.Errorf("%s is already served", path)
		}
		if err := os.Remove(path); err != nil {
			return nil, err
		}
	}
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0o666); err != nil {
		_ = listener.Close()
		return nil, err
	}
	return listener, nil
}
