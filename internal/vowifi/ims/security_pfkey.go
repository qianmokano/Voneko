package ims

import (
	"encoding/hex"
	"fmt"

	"vocat/internal/netd"
)

// buildPFKeyPlan expresses the ipsec-3gpp SA set (the same SAs and flows as
// the XFRM plan) for the KAME PF_KEY stack used by macOS. Policies bind to
// their SA through "unique" request IDs, which KAME limits to 1-0x3fff.
func buildPFKeyPlan(config IPSecSAConfig) (netd.IPsecPlan, error) {
	if err := validateIPSecSAConfig(config); err != nil {
		return netd.IPsecPlan{}, err
	}
	var encryption, encryptionKey string
	switch ipsecEncryptionAlgorithm(config) {
	case "aes-cbc":
		encryption, encryptionKey = "aes-cbc", hex.EncodeToString(config.EncryptionKey)
	case "des-ede3-cbc":
		encryption, encryptionKey = "3des-cbc", hex.EncodeToString(config.EncryptionKey)
	case "null":
		encryption = "null"
	default:
		return netd.IPsecPlan{}, fmt.Errorf("ims: unsupported ipsec-3gpp encryption %q", config.EncryptionAlgorithm)
	}
	integrity := "hmac-sha1"
	if ipsecIntegrityAlgorithm(config) == "hmac-md5-96" {
		integrity = "hmac-md5"
	}
	integrityKey := hex.EncodeToString(config.IntegrityKey)

	clientReqID := pfkeyReqID(clientPairReqID(config))
	serverReqID := pfkeyReqID(serverPairReqID(config))
	if serverReqID == clientReqID {
		serverReqID = clientReqID%netd.MaxIPsecReqID + 1
	}
	reqIDs := map[uint32]uint32{
		clientPairReqID(config): clientReqID,
		serverPairReqID(config): serverReqID,
	}
	local, remote := config.LocalIP.String(), config.RemoteIP.String()
	sa := func(source, destination string, spi, reqid uint32) netd.IPsecSA {
		return netd.IPsecSA{
			Source: source, Destination: destination, SPI: spi, ReqID: reqid,
			Encryption: encryption, EncryptionKey: encryptionKey,
			Integrity: integrity, IntegrityKey: integrityKey,
		}
	}
	plan := netd.IPsecPlan{SAs: []netd.IPsecSA{
		sa(local, remote, config.PCSCFServerSPI, clientReqID),
		sa(remote, local, config.UEClientSPI, clientReqID),
		sa(remote, local, config.UEServerSPI, serverReqID),
		sa(local, remote, config.PCSCFClientSPI, serverReqID),
	}}
	for _, flow := range xfrmFlows(config) {
		source, destination := local, remote
		if flow.direction == "in" {
			source, destination = remote, local
		}
		for _, protocol := range flow.protocols {
			plan.Policies = append(plan.Policies, netd.IPsecPolicy{
				Source: source, Destination: destination,
				SourcePort: flow.sourcePort, DestinationPort: flow.destinationPort,
				Protocol: protocol, Direction: flow.direction,
				ReqID: reqIDs[flow.reqid],
			})
		}
	}
	return plan, nil
}

func pfkeyReqID(reqid uint32) uint32 {
	return reqid%netd.MaxIPsecReqID + 1
}
