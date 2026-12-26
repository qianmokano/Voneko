//go:build darwin

package ims

import (
	"context"
	"errors"
	"testing"

	"vocat/internal/netd"
)

type fakeIPsecHelper struct {
	plans   []netd.IPsecPlan
	removed []string
	closed  bool
	err     error
	done    chan struct{}
}

func (helper *fakeIPsecHelper) InstallIPsec(_ context.Context, plan netd.IPsecPlan) (string, error) {
	if helper.err != nil {
		return "", helper.err
	}
	helper.plans = append(helper.plans, plan)
	return "1", nil
}

func (helper *fakeIPsecHelper) RemoveIPsec(_ context.Context, id string) error {
	helper.removed = append(helper.removed, id)
	return nil
}

func (helper *fakeIPsecHelper) Done() <-chan struct{} { return helper.done }

func (helper *fakeIPsecHelper) Close() error { helper.closed = true; return nil }

func withIPsecHelper(t *testing.T, helper *fakeIPsecHelper) {
	t.Helper()
	previous := dialIPsecHelper
	dialIPsecHelper = func(context.Context) (ipsecHelper, error) { return helper, nil }
	t.Cleanup(func() { dialIPsecHelper = previous })
}

func TestDarwinIPSecInstallerLifecycle(t *testing.T) {
	helper := &fakeIPsecHelper{}
	withIPsecHelper(t, helper)
	handle, err := darwinIPSecInstaller{}.Install(context.Background(), testIPSecSAConfig())
	if err != nil {
		t.Fatal(err)
	}
	if len(helper.plans) != 1 || len(helper.plans[0].SAs) != 4 || helper.closed {
		t.Fatalf("helper = %+v", helper)
	}
	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(helper.removed) != 1 || helper.removed[0] != "1" || !helper.closed {
		t.Fatalf("helper after close = %+v", helper)
	}
}

func TestDarwinIPSecInstallerFailure(t *testing.T) {
	helper := &fakeIPsecHelper{err: errors.New("setkey rejected")}
	withIPsecHelper(t, helper)
	if _, err := (darwinIPSecInstaller{}).Install(context.Background(), testIPSecSAConfig()); !errors.Is(err, ErrIPSecInstall) {
		t.Fatalf("err = %v", err)
	}
	if !helper.closed {
		t.Fatal("helper left open")
	}
}

func TestDarwinIPSecCloseAfterHelperWentAway(t *testing.T) {
	helper := &fakeIPsecHelper{done: make(chan struct{})}
	withIPsecHelper(t, helper)
	handle, err := darwinIPSecInstaller{}.Install(context.Background(), testIPSecSAConfig())
	if err != nil {
		t.Fatal(err)
	}
	close(helper.done)
	if err := handle.Close(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(helper.removed) != 0 || !helper.closed {
		t.Fatalf("helper after close = %+v", helper)
	}
}
