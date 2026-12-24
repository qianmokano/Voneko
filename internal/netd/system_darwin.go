//go:build darwin

package netd

import (
	"context"
	"fmt"
	"net"
	"net/netip"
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

// ConfigureIPv6 adds an IPv6 address with the given prefix length. A zero mtu
// keeps the interface's current one.
func (DarwinSystem) ConfigureIPv6(iface, address string, prefix, mtu int) error {
	if mtu > 0 {
		if err := run("/sbin/ifconfig", iface, "mtu", strconv.Itoa(mtu)); err != nil {
			return err
		}
	}
	return run("/sbin/ifconfig", iface, "inet6", address, "prefixlen", strconv.Itoa(prefix), "alias", "up")
}

func familyFlag(family string) string {
	if family == FamilyInet6 {
		return "-inet6"
	}
	return "-inet"
}

// AddScopedDefault installs "default -interface iface" scoped to iface. Only
// sockets bound to iface (IP_BOUND_IF, or to one of its addresses) see it;
// the primary default route is unchanged.
func (DarwinSystem) AddScopedDefault(iface, family string) error {
	flag := familyFlag(family)
	_ = run("/sbin/route", "-n", "delete", flag, "-ifscope", iface, "default")
	return run("/sbin/route", "-n", "add", flag, "-ifscope", iface, "default", "-interface", iface)
}

// RemoveScopedDefault deletes the scoped default route. It fails harmlessly
// when the interface is already gone.
func (DarwinSystem) RemoveScopedDefault(iface, family string) error {
	return run("/sbin/route", "-n", "delete", familyFlag(family), "-ifscope", iface, "default")
}

// UTUNOwnsAddress checks the live interface list.
func (DarwinSystem) UTUNOwnsAddress(address netip.Addr) bool {
	interfaces, err := net.Interfaces()
	if err != nil {
		return false
	}
	for _, iface := range interfaces {
		if !ValidUTUNName(iface.Name) {
			continue
		}
		unit, err := strconv.Atoi(strings.TrimPrefix(iface.Name, "utun"))
		if err != nil || unit < MinUTUNUnit || unit > MaxUTUNUnit {
			continue
		}
		addresses, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, value := range addresses {
			prefix, ok := value.(*net.IPNet)
			if !ok {
				continue
			}
			if candidate, ok := netip.AddrFromSlice(prefix.IP); ok && candidate.Unmap() == address {
				return true
			}
		}
	}
	return false
}

func runSetkey(script string) error {
	ctx, cancel := context.WithTimeout(context.Background(), commandTimout)
	defer cancel()
	command := exec.CommandContext(ctx, "/usr/sbin/setkey", "-c")
	command.Stdin = strings.NewReader(script)
	output, err := command.CombinedOutput()
	// setkey -c reports per-line failures on its output with a zero exit.
	if text := strings.TrimSpace(string(output)); err != nil || text != "" {
		if err == nil {
			err = fmt.Errorf("rejected")
		}
		return fmt.Errorf("setkey: %w: %s", err, text)
	}
	return nil
}

// InstallIPsec applies the plan through PF_KEY one entry at a time, so a
// failure (for example an SPI that already exists) rolls back exactly the
// entries this call added.
func (DarwinSystem) InstallIPsec(plan IPsecPlan) error {
	entries := plan.installEntries()
	for index, entry := range entries {
		if err := runSetkey(entry.add); err != nil {
			for undo := index - 1; undo >= 0; undo-- {
				_ = runSetkey(entries[undo].remove)
			}
			return err
		}
	}
	return nil
}

// RemoveIPsec deletes every entry of the plan, tolerating ones already gone.
func (DarwinSystem) RemoveIPsec(plan IPsecPlan) error {
	err := runSetkey(plan.removeScript())
	if err != nil && strings.Contains(err.Error(), "No such file or directory") {
		return nil
	}
	return err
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
