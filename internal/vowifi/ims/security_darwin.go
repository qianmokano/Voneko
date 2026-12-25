//go:build darwin

package ims

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"vocat/internal/netd"
)

// ipsecHelper is the voneko-netd surface used for ipsec-3gpp.
type ipsecHelper interface {
	InstallIPsec(ctx context.Context, plan netd.IPsecPlan) (string, error)
	RemoveIPsec(ctx context.Context, id string) error
	// Done is closed when the helper connection ends.
	Done() <-chan struct{}
	Close() error
}

var dialIPsecHelper = func(ctx context.Context) (ipsecHelper, error) {
	return netd.Dial(ctx, netd.SocketPath())
}

type darwinIPSecInstaller struct{}

func defaultIPSecInstaller() IPSecSAInstaller { return darwinIPSecInstaller{} }

// darwinIPSecHandle keeps its helper connection open for the SA lifetime:
// voneko-netd removes the plan if this process goes away.
type darwinIPSecHandle struct {
	mu     sync.Mutex
	helper ipsecHelper
	id     string
	closed bool
}

func (darwinIPSecInstaller) Install(ctx context.Context, config IPSecSAConfig) (IPSecSAHandle, error) {
	plan, err := buildPFKeyPlan(config)
	if err != nil {
		return nil, err
	}
	helper, err := dialIPsecHelper(ctx)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrIPSecInstall, netd.Explain(err))
	}
	id, err := helper.InstallIPsec(ctx, plan)
	// The plan held the only other copy of the keys.
	for index := range plan.SAs {
		plan.SAs[index].EncryptionKey, plan.SAs[index].IntegrityKey = "", ""
	}
	if err != nil {
		_ = helper.Close()
		return nil, fmt.Errorf("%w: %v", ErrIPSecInstall, err)
	}
	return &darwinIPSecHandle{helper: helper, id: id}, nil
}

func (handle *darwinIPSecHandle) Close(ctx context.Context) error {
	handle.mu.Lock()
	defer handle.mu.Unlock()
	if handle.closed {
		return nil
	}
	handle.closed = true
	select {
	case <-handle.helper.Done():
		// The helper removes a connection's plans when it ends.
		return handle.helper.Close()
	default:
	}
	removeErr := handle.helper.RemoveIPsec(ctx, handle.id)
	return errors.Join(removeErr, handle.helper.Close())
}
