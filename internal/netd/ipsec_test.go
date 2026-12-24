package netd

import (
	"context"
	"errors"
	"net/netip"
	"strings"
	"testing"
	"time"
)

func testPlan() IPsecPlan {
	key := strings.Repeat("ab", 16)
	auth := strings.Repeat("cd", 20)
	return IPsecPlan{
		SAs: []IPsecSA{
			{Source: "10.0.0.2", Destination: "10.9.9.9", SPI: 0x1001, ReqID: 7, Encryption: "aes-cbc", EncryptionKey: key, Integrity: "hmac-sha1", IntegrityKey: auth},
			{Source: "10.9.9.9", Destination: "10.0.0.2", SPI: 0x1002, ReqID: 7, Encryption: "null", Integrity: "hmac-sha1", IntegrityKey: auth},
		},
		Policies: []IPsecPolicy{
			{Source: "10.0.0.2", Destination: "10.9.9.9", SourcePort: 5100, DestinationPort: 5060, Protocol: "tcp", Direction: "out", ReqID: 7},
			{Source: "10.9.9.9", Destination: "10.0.0.2", DestinationPort: 5101, Protocol: "udp", Direction: "in", ReqID: 7},
		},
	}
}

func TestIPsecPlanScripts(t *testing.T) {
	plan := testPlan()
	if err := plan.validate(); err != nil {
		t.Fatal(err)
	}
	install := plan.installScript()
	for _, want := range []string{
		"add 10.0.0.2 10.9.9.9 esp 0x00001001 -m transport -u 7 -r 32 -E aes-cbc 0x" + strings.Repeat("ab", 16) + " -A hmac-sha1 0x",
		"add 10.9.9.9 10.0.0.2 esp 0x00001002 -m transport -u 7 -r 32 -E null -A hmac-sha1",
		"spdadd 10.0.0.2[5100] 10.9.9.9[5060] tcp -P out ipsec esp/transport//unique:7;",
		"spdadd 10.9.9.9[any] 10.0.0.2[5101] udp -P in ipsec esp/transport//unique:7;",
	} {
		if !strings.Contains(install, want) {
			t.Fatalf("install script lacks %q:\n%s", want, install)
		}
	}
	remove := plan.removeScript()
	if strings.Index(remove, "delete 10.0.0.2") > strings.Index(remove, "spddelete") {
		t.Fatalf("SAs must go before policies:\n%s", remove)
	}
	if !strings.Contains(remove, "spddelete 10.9.9.9[any] 10.0.0.2[5101] udp -P in;") {
		t.Fatalf("remove script:\n%s", remove)
	}
	locals := plan.LocalAddresses()
	if len(locals) != 1 || locals[0] != netip.MustParseAddr("10.0.0.2") {
		t.Fatalf("local addresses = %v", locals)
	}
}

func TestIPsecPlanValidation(t *testing.T) {
	mutations := map[string]func(*IPsecPlan){
		"empty":         func(plan *IPsecPlan) { plan.Policies = nil },
		"short key":     func(plan *IPsecPlan) { plan.SAs[0].EncryptionKey = "abcd" },
		"null with key": func(plan *IPsecPlan) { plan.SAs[1].EncryptionKey = "00" },
		"bad alg":       func(plan *IPsecPlan) { plan.SAs[0].Encryption = "aes-gcm; flush" },
		"injection":     func(plan *IPsecPlan) { plan.SAs[0].Source = "10.0.0.2; flush" },
		"reqid range":   func(plan *IPsecPlan) { plan.SAs[0].ReqID = MaxIPsecReqID + 1 },
		"orphan reqid":  func(plan *IPsecPlan) { plan.Policies[0].ReqID = 9 },
		"protocol":      func(plan *IPsecPlan) { plan.Policies[0].Protocol = "icmp" },
		"port":          func(plan *IPsecPlan) { plan.Policies[0].SourcePort = 70000 },
		"family":        func(plan *IPsecPlan) { plan.Policies[0].Destination = "2001:db8::1" },
		"low spi":       func(plan *IPsecPlan) { plan.SAs[0].SPI = 1 },
	}
	for name, mutate := range mutations {
		plan := testPlan()
		mutate(&plan)
		if err := plan.validate(); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestIPsecInstallRequiresOwnedAddressAndCleansUp(t *testing.T) {
	system := &fakeSystem{owned: map[netip.Addr]bool{}}
	path := startServer(t, system, 501, true)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client, err := Dial(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := client.InstallIPsec(ctx, testPlan()); err == nil || !strings.Contains(err.Error(), "not on a Voneko utun") {
		t.Fatalf("install on a foreign address: %v", err)
	}
	system.mu.Lock()
	system.owned[netip.MustParseAddr("10.0.0.2")] = true
	system.mu.Unlock()
	id, err := client.InstallIPsec(ctx, testPlan())
	if err != nil {
		t.Fatal(err)
	}
	second, err := client.InstallIPsec(ctx, testPlan())
	if err != nil || second == id {
		t.Fatalf("second plan id %q, %v", second, err)
	}
	if err := client.RemoveIPsec(ctx, id); err != nil {
		t.Fatal(err)
	}
	if err := client.RemoveIPsec(ctx, id); err == nil {
		t.Fatal("removed the same plan twice")
	}
	_ = client.Close()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		system.mu.Lock()
		gone := len(system.ipsecGone)
		system.mu.Unlock()
		if gone == 2 {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("remaining IPsec plan was not removed on disconnect")
}

func TestIPsecInstallFailureLeavesOtherEntries(t *testing.T) {
	system := &fakeSystem{owned: map[netip.Addr]bool{netip.MustParseAddr("10.0.0.2"): true}, ipsecErr: errors.New("setkey failed")}
	path := startServer(t, system, 501, true)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client, err := Dial(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	if _, err := client.InstallIPsec(ctx, testPlan()); err == nil {
		t.Fatal("install succeeded")
	}
	system.mu.Lock()
	defer system.mu.Unlock()
	// Rollback belongs to InstallIPsec; the server must not delete entries
	// that may belong to someone else.
	if len(system.ipsecGone) != 0 {
		t.Fatalf("server removed a plan it never installed: %d", len(system.ipsecGone))
	}
}

func TestIPv6Requests(t *testing.T) {
	valid := Request{Op: OpConfigureIPv6, Interface: "utun900", Address: "2001:db8::5", Prefix: 64}
	if err := valid.validate(); err != nil {
		t.Fatal(err)
	}
	for _, request := range []Request{
		{Op: OpConfigureIPv6, Interface: "utun900", Address: "10.0.0.1", Prefix: 64},
		{Op: OpConfigureIPv6, Interface: "utun900", Address: "fe80::1", Prefix: 64},
		{Op: OpConfigureIPv6, Interface: "utun900", Address: "2001:db8::5", Prefix: 129},
		{Op: OpConfigureIPv6, Interface: "utun900", Address: "2001:db8::5", Prefix: 64, MTU: 1160},
		{Op: OpAddScopedDefault, Interface: "utun900", Family: "link"},
	} {
		if err := request.validate(); err == nil {
			t.Errorf("accepted %+v", request)
		}
	}
}
