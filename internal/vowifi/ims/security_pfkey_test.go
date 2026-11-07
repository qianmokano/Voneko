package ims

import (
	"strings"
	"testing"
)

func TestPFKeyPlanMirrorsXFRMFlows(t *testing.T) {
	config := testIPSecSAConfig()
	plan, err := buildPFKeyPlan(config)
	if err != nil {
		t.Fatal(err)
	}
	if len(plan.SAs) != 4 {
		t.Fatalf("SAs = %d", len(plan.SAs))
	}
	outbound := map[uint32]uint32{}
	for _, sa := range plan.SAs {
		if sa.Encryption != "aes-cbc" || sa.Integrity != "hmac-sha1" || sa.EncryptionKey != strings.Repeat("11", 16) {
			t.Fatalf("SA algorithms %+v", sa)
		}
		if sa.ReqID == 0 || sa.ReqID > 0x3fff {
			t.Fatalf("reqid %d", sa.ReqID)
		}
		if sa.Source == "10.0.0.2" {
			outbound[sa.SPI] = sa.ReqID
		}
	}
	if outbound[config.PCSCFServerSPI] == outbound[config.PCSCFClientSPI] {
		t.Fatal("client and server outbound SAs share a reqid")
	}
	// Each XFRM flow/protocol maps to one policy bound to the right SA.
	want := 0
	for _, flow := range xfrmFlows(config) {
		want += len(flow.protocols)
	}
	if len(plan.Policies) != want {
		t.Fatalf("policies = %d, want %d", len(plan.Policies), want)
	}
	for _, policy := range plan.Policies {
		if policy.Direction == "out" && policy.SourcePort == config.UEClientPort && policy.ReqID != outbound[config.PCSCFServerSPI] {
			t.Fatalf("UE-client policy bound to reqid %d", policy.ReqID)
		}
		if policy.Direction == "out" && policy.SourcePort == config.UEServerPort && policy.ReqID != outbound[config.PCSCFClientSPI] {
			t.Fatalf("UE-server policy bound to reqid %d", policy.ReqID)
		}
	}
}

func TestPFKeyPlanAlgorithms(t *testing.T) {
	config := testIPSecSAConfig()
	config.EncryptionAlgorithm = "null"
	config.EncryptionKey = nil
	config.IntegrityAlgorithm = "hmac-md5-96"
	config.IntegrityKey = []byte(strings.Repeat("\x22", 16))
	plan, err := buildPFKeyPlan(config)
	if err != nil {
		t.Fatal(err)
	}
	if plan.SAs[0].Encryption != "null" || plan.SAs[0].EncryptionKey != "" || plan.SAs[0].Integrity != "hmac-md5" {
		t.Fatalf("SA %+v", plan.SAs[0])
	}
	config = testIPSecSAConfig()
	config.EncryptionAlgorithm = "des-ede3-cbc"
	config.EncryptionKey = []byte(strings.Repeat("\x33", 24))
	if plan, err = buildPFKeyPlan(config); err != nil || plan.SAs[0].Encryption != "3des-cbc" {
		t.Fatalf("3DES plan %+v, %v", plan.SAs, err)
	}
}
