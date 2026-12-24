import Foundation
import Testing
@testable import VonekoKit

@Suite struct DeviceDiscoveryTests {
    /// Shape copied from a live daemon (identifiers replaced).
    static let discovered = #"""
    {"data":{"devices":[
      {"at_port":"usb:0-1:if2","at_ports":["usb:0-1:if1","usb:0-1:if2","usb:0-1:if3"],"configured":false,
       "configured_id":"","control_path":"usb:0-1:if4","degraded":false,"device_type":"","discovery_issue":"",
       "discovery_key":"usb-2c7c-0125-0-1","driver_name":"EC25","hardware_kind":"","imei":"000000000000000",
       "mode":"qmi","net_interface":"","network_capable":true,"product_id":293,"reader_name":"",
       "usb_path":"usb:0-1","vendor_id":11388},
      {"configured":true,"configured_id":"reader","discovery_key":"pcsc-reader","hardware_kind":"pcsc",
       "mode":"pcsc","reader_name":"Reader 0","vendor_id":0,"product_id":0}
    ]}}
    """#

    @Test func decodesDiscoveredDevices() throws {
        let response = try VonekoClient.decode(DiscoveredDevicesResponse.self, status: 200, body: Array(Self.discovered.utf8))
        let modem = try #require(response.devices.first)
        #expect(modem.id == "usb-2c7c-0125-0-1")
        #expect(modem.configured == false)
        #expect(modem.backend == "qmi")
        #expect(modem.usbID == "2c7c:0125")
        let reader = response.devices[1]
        #expect(reader.isReader)
        #expect(reader.backend == "pcsc")
        #expect(reader.usbID == nil)
    }

    @Test func encodesCreateRequest() throws {
        let response = try VonekoClient.decode(DiscoveredDevicesResponse.self, status: 200, body: Array(Self.discovered.utf8))
        let config = NewDeviceConfig(discovered: response.devices[0], id: "modem-2", name: "Modem 2", deviceType: "pcie_ec20_ec25")
        let object = try #require(JSONSerialization.jsonObject(with: VonekoJSON.encoder.encode(config)) as? [String: Any])
        #expect(object["id"] as? String == "modem-2")
        #expect(object["device_type"] as? String == "pcie_ec20_ec25")
        #expect(object["control_device"] as? String == "usb:0-1:if4")
        #expect(object["at_port"] as? String == "usb:0-1:if2")
        #expect(object["usb_path"] as? String == "usb:0-1")
        #expect(object["modem_imei"] as? String == "000000000000000")
        #expect(object["device_backend"] as? String == "qmi")
        #expect(object["esim_transport"] as? String == "qmi")
        #expect(object["sim_pin"] as? String == "")
    }
}
