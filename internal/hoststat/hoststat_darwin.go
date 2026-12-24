//go:build darwin

// Package hoststat reads macOS host utilization: CPU ticks and VM statistics
// from Mach, 64-bit interface byte counters from the routing sysctl, and
// static identities from sysctl.
package hoststat

/*
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <stdlib.h>
#include <string.h>

static int voneko_cpu_ticks(unsigned long long *user, unsigned long long *sys, unsigned long long *idle, unsigned long long *nice) {
	host_cpu_load_info_data_t info;
	mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
	if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&info, &count) != KERN_SUCCESS) {
		return -1;
	}
	*user = info.cpu_ticks[CPU_STATE_USER];
	*sys = info.cpu_ticks[CPU_STATE_SYSTEM];
	*idle = info.cpu_ticks[CPU_STATE_IDLE];
	*nice = info.cpu_ticks[CPU_STATE_NICE];
	return 0;
}

// Pages counted as "Memory Used" by Activity Monitor: app memory (internal
// minus purgeable), wired and compressed.
static int voneko_vm_used_pages(unsigned long long *used, unsigned long long *page_size) {
	vm_statistics64_data_t vm;
	mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
	if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) {
		return -1;
	}
	vm_size_t size = 0;
	if (host_page_size(mach_host_self(), &size) != KERN_SUCCESS) {
		return -1;
	}
	unsigned long long app = vm.internal_page_count > vm.purgeable_count ? vm.internal_page_count - vm.purgeable_count : 0;
	*used = app + vm.wire_count + vm.compressor_page_count;
	*page_size = size;
	return 0;
}

typedef struct {
	char name[IF_NAMESIZE + 1];
	unsigned long long ibytes;
	unsigned long long obytes;
} voneko_if_counter;

// voneko_if_counters fills out with up to max interfaces from NET_RT_IFLIST2,
// whose if_msghdr2 carries 64-bit counters (getifaddrs' if_data is 32-bit).
static int voneko_if_counters(voneko_if_counter *out, int max) {
	int mib[6] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
	size_t length = 0;
	if (sysctl(mib, 6, NULL, &length, NULL, 0) < 0) {
		return -1;
	}
	char *buffer = malloc(length);
	if (buffer == NULL) {
		return -1;
	}
	if (sysctl(mib, 6, buffer, &length, NULL, 0) < 0) {
		free(buffer);
		return -1;
	}
	int found = 0;
	for (char *next = buffer; next < buffer + length && found < max;) {
		struct if_msghdr *header = (struct if_msghdr *)next;
		if (header->ifm_msglen == 0) {
			break;
		}
		if (header->ifm_type == RTM_IFINFO2) {
			struct if_msghdr2 *info = (struct if_msghdr2 *)next;
			struct sockaddr_dl *link = (struct sockaddr_dl *)(info + 1);
			size_t name_length = link->sdl_nlen;
			if (name_length > IF_NAMESIZE) {
				name_length = IF_NAMESIZE;
			}
			memcpy(out[found].name, link->sdl_data, name_length);
			out[found].name[name_length] = 0;
			out[found].ibytes = info->ifm_data.ifi_ibytes;
			out[found].obytes = info->ifm_data.ifi_obytes;
			found++;
		}
		next += header->ifm_msglen;
	}
	free(buffer);
	return found;
}
*/
import "C"

import (
	"errors"
	"fmt"
	"strings"
	"unsafe"

	"golang.org/x/sys/unix"
)

const maxInterfaces = 512

// CPUTicks returns the aggregate idle and total CPU ticks since boot.
func CPUTicks() (idle, total uint64, ok bool) {
	var user, system, idleTicks, nice C.ulonglong
	if C.voneko_cpu_ticks(&user, &system, &idleTicks, &nice) != 0 {
		return 0, 0, false
	}
	idle = uint64(idleTicks)
	total = uint64(user) + uint64(system) + uint64(idleTicks) + uint64(nice)
	return idle, total, total > 0
}

// Memory returns used and total physical memory in bytes.
func Memory() (used, total uint64, ok bool) {
	total, err := unix.SysctlUint64("hw.memsize")
	if err != nil || total == 0 {
		return 0, 0, false
	}
	var pages, pageSize C.ulonglong
	if C.voneko_vm_used_pages(&pages, &pageSize) != 0 {
		return 0, total, false
	}
	used = uint64(pages) * uint64(pageSize)
	if used > total {
		used = total
	}
	return used, total, true
}

// DataVolumePath is the writable APFS volume holding user data; "/" is the
// sealed, read-only system snapshot on macOS 11+.
const DataVolumePath = "/System/Volumes/Data"

// Disk returns used, available and total bytes of the data volume.
func Disk() (used, available, total uint64, ok bool) {
	var stat unix.Statfs_t
	if err := unix.Statfs(DataVolumePath, &stat); err != nil || stat.Blocks == 0 {
		if err := unix.Statfs("/", &stat); err != nil || stat.Blocks == 0 {
			return 0, 0, 0, false
		}
	}
	blockSize := uint64(stat.Bsize)
	total = stat.Blocks * blockSize
	free := stat.Bfree * blockSize
	available = stat.Bavail * blockSize
	return total - free, available, total, true
}

// InterfaceCounter holds cumulative byte counters for one interface.
type InterfaceCounter struct {
	Name    string
	RxBytes uint64
	TxBytes uint64
}

// InterfaceCounters lists every interface with its 64-bit byte counters.
func InterfaceCounters() ([]InterfaceCounter, error) {
	buffer := make([]C.voneko_if_counter, maxInterfaces)
	count := C.voneko_if_counters((*C.voneko_if_counter)(unsafe.Pointer(&buffer[0])), C.int(len(buffer)))
	if count < 0 {
		return nil, errors.New("hoststat: read interface counters")
	}
	result := make([]InterfaceCounter, 0, int(count))
	for index := range int(count) {
		item := buffer[index]
		result = append(result, InterfaceCounter{
			Name:    C.GoString(&item.name[0]),
			RxBytes: uint64(item.ibytes),
			TxBytes: uint64(item.obytes),
		})
	}
	return result, nil
}

// Counters returns the byte counters of one interface.
func Counters(name string) (rx, tx uint64, err error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return 0, 0, errors.New("interface name is empty")
	}
	counters, err := InterfaceCounters()
	if err != nil {
		return 0, 0, err
	}
	for _, counter := range counters {
		if counter.Name == name {
			return counter.RxBytes, counter.TxBytes, nil
		}
	}
	return 0, 0, fmt.Errorf("interface %s not found", name)
}

// CPUModel returns the CPU brand string, for example "Apple M3 Pro".
func CPUModel() string {
	model, _ := unix.Sysctl("machdep.cpu.brand_string")
	model = strings.TrimSpace(model)
	if cores, err := unix.SysctlUint32("hw.ncpu"); err == nil && cores > 0 && model != "" {
		return fmt.Sprintf("%s · %d cores", model, cores)
	}
	return model
}

// HardwareModel returns the Mac model identifier, for example "Mac15,8".
func HardwareModel() string {
	model, _ := unix.Sysctl("hw.model")
	return strings.TrimSpace(model)
}
