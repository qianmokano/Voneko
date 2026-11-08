//go:build unix

package binwatch

import (
	"fmt"
	"os"
	"syscall"
)

func identify(path string) (fileID, error) {
	info, err := os.Stat(path)
	if err != nil {
		return fileID{}, err
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return fileID{}, fmt.Errorf("no inode for %s", path)
	}
	return fileID{device: uint64(stat.Dev), inode: uint64(stat.Ino), size: info.Size(), modified: info.ModTime()}, nil
}
