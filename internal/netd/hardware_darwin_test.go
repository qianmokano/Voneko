//go:build darwin && hardware

package netd

import (
	"context"
	"net"
	"strings"
	"testing"
	"time"
)

// TestHardwareHelperOperations exercises the installed voneko-netd: a utun
// with IPv4/IPv6 and scoped routes, then an ipsec-3gpp-shaped PF_KEY plan.
func TestHardwareHelperOperations(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	client, err := Dial(ctx, SocketPath())
	if err != nil {
		t.Skipf("voneko-netd unavailable: %v", err)
	}
	defer client.Close()
	file, name, err := client.OpenUTUN(ctx, 999)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if err := client.ConfigureIPv4(ctx, name, "10.200.0.2", "10.200.0.2", 1380); err != nil {
		t.Fatal(err)
	}
	if err := client.ConfigureIPv6(ctx, name, "fd00:200::2", 64, 1280); err != nil {
		t.Fatal(err)
	}
	for _, family := range []string{FamilyInet, FamilyInet6} {
		if err := client.AddScopedDefaultFamily(ctx, name, family); err != nil {
			t.Fatalf("%s route: %v", family, err)
		}
	}
	iface, err := net.InterfaceByName(name)
	if err != nil {
		t.Fatal(err)
	}
	addresses, _ := iface.Addrs()
	t.Logf("%s addresses %v", name, addresses)

	key := strings.Repeat("11", 16)
	auth := strings.Repeat("22", 20)
	plan := IPsecPlan{
		SAs: []IPsecSA{
			{Source: "10.200.0.2", Destination: "10.200.0.3", SPI: 0x20000002, ReqID: 11, Encryption: "aes-cbc", EncryptionKey: key, Integrity: "hmac-sha1", IntegrityKey: auth},
			{Source: "10.200.0.3", Destination: "10.200.0.2", SPI: 0x10000001, ReqID: 11, Encryption: "aes-cbc", EncryptionKey: key, Integrity: "hmac-sha1", IntegrityKey: auth},
			{Source: "10.200.0.3", Destination: "10.200.0.2", SPI: 0x10000002, ReqID: 12, Encryption: "null", Integrity: "hmac-md5", IntegrityKey: strings.Repeat("33", 16)},
			{Source: "10.200.0.2", Destination: "10.200.0.3", SPI: 0x20000001, ReqID: 12, Encryption: "3des-cbc", EncryptionKey: strings.Repeat("44", 24), Integrity: "hmac-sha1", IntegrityKey: auth},
		},
		Policies: []IPsecPolicy{
			{Source: "10.200.0.2", Destination: "10.200.0.3", SourcePort: 40666, DestinationPort: 50600, Protocol: "tcp", Direction: "out", ReqID: 11},
			{Source: "10.200.0.2", Destination: "10.200.0.3", SourcePort: 40666, DestinationPort: 50600, Protocol: "udp", Direction: "out", ReqID: 11},
			{Source: "10.200.0.3", Destination: "10.200.0.2", SourcePort: 50600, DestinationPort: 40666, Protocol: "tcp", Direction: "in", ReqID: 11},
			{Source: "10.200.0.3", Destination: "10.200.0.2", DestinationPort: 55610, Protocol: "udp", Direction: "in", ReqID: 12},
			{Source: "10.200.0.2", Destination: "10.200.0.3", SourcePort: 55610, DestinationPort: 50601, Protocol: "tcp", Direction: "out", ReqID: 12},
		},
	}
	id, err := client.InstallIPsec(ctx, plan)
	if err != nil {
		t.Fatalf("install: %v", err)
	}
	if err := client.RemoveIPsec(ctx, id); err != nil {
		t.Fatalf("remove: %v", err)
	}
	id, err = client.InstallIPsec(ctx, plan)
	if err != nil {
		t.Fatalf("reinstall after remove: %v", err)
	}
	// A duplicate install must fail and leave the first plan intact.
	if _, err := client.InstallIPsec(ctx, plan); err == nil {
		t.Fatal("duplicate SA install succeeded")
	}
	if err := client.RemoveIPsec(ctx, id); err != nil {
		t.Fatalf("remove after rejected duplicate (first plan was damaged): %v", err)
	}
}
