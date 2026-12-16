import Testing
@testable import Semono

struct HardwareConnectionTests {
    private var tunneled: [String: [String: Any]] {
        [
            "State:/Network/Global/IPv4": ["PrimaryService": "tunnel", "PrimaryInterface": "utun3"],
            "Setup:/Network/Service/tunnel/Interface": ["DeviceName": "utun3", "Type": "VPN"],
            "State:/Network/Service/tunnel/IPv4": ["InterfaceName": "utun3", "Router": "10.0.0.1"],
            "Setup:/Network/Global/IPv4": ["ServiceOrder": ["tunnel", "lan", "wifi"]],
            "Setup:/Network/Service/lan/Interface": ["DeviceName": "en5", "Hardware": "Ethernet"],
            "Setup:/Network/Service/wifi/Interface": ["DeviceName": "en0", "Hardware": "AirPort", "Type": "Ethernet"],
            "State:/Network/Service/wifi/IPv4": ["InterfaceName": "en0", "Router": "192.168.1.1"]
        ]
    }

    @Test func tunnelUsesPhysicalWiFiCountersAndSkipsLocalOnlyEthernet() {
        var values = tunneled
        values["State:/Network/Service/lan/IPv4"] = ["InterfaceName": "en5"]
        #expect(HardwareConnection.resolve(values) == .init(kind: .wifi, interface: "en0"))
    }

    @Test func tunnelRespectsServiceOrderAndUSBSharing() {
        var values = tunneled
        values["State:/Network/Service/lan/IPv4"] = ["InterfaceName": "en5", "Router": "192.168.2.1"]
        #expect(HardwareConnection.resolve(values) == .init(kind: .ethernet, interface: "en5"))
        values["Setup:/Network/Service/lan/Interface"]?["UserDefinedName"] = "iPhone USB"
        #expect(HardwareConnection.resolve(values) == .init(kind: .iPhone, interface: "en5"))
    }

    @Test func physicalIPv6PrimaryBeatsFallbackServiceOrder() {
        var values = tunneled
        values["State:/Network/Global/IPv6"] = ["PrimaryService": "wifi", "PrimaryInterface": "en0"]
        values["State:/Network/Service/lan/IPv4"] = ["InterfaceName": "en5", "Router": "192.168.2.1"]
        values["Setup:/Network/Service/wifi/Interface"]?["UserDefinedName"] = "iPhone Wi-Fi"
        #expect(HardwareConnection.resolve(values) == .init(kind: .wifi, interface: "en0"))
    }

    @Test func noPhysicalRouteNeverInventsEthernet() {
        var values = tunneled
        values["State:/Network/Service/wifi/IPv4"] = nil
        #expect(HardwareConnection.resolve(values) == nil)
        #expect(HardwareConnection.resolve([:]) == nil)
    }
}
