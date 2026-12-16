import CoreWLAN
import Foundation
import SystemConfiguration

/// The HUD and menu bar describe the physical link. Both the label and
/// byte counters must follow the same interface, even with a full tunnel.
struct HardwareConnection: Equatable {
    enum Kind: String {
        case wifi = "WiFi"
        case ethernet = "Eth"
        case iPhone = "iPhone"
    }

    let kind: Kind
    let interface: String

    private static let globals = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
    private static let setup = "Setup:/Network/Global/IPv4"

    static func read() -> (type: String?, rssi: Int?, interface: String?) {
        guard let store = SCDynamicStoreCreate(nil, "Semono" as CFString, nil, nil) else {
            return (nil, nil, nil)
        }
        let patterns = ["Setup:/Network/Service/[^/]+/Interface", "State:/Network/Service/[^/]+/IPv[46]"]
        guard let values = SCDynamicStoreCopyMultiple(
            store, (globals + [setup]) as CFArray, patterns as CFArray
        ) as? [String: [String: Any]] else { return (nil, nil, nil) }

        guard let link = resolve(values) else {
            let connected = globals.contains { values[$0]?["PrimaryInterface"] != nil }
            return (connected ? nil : "Offline", nil, nil)
        }
        let rssi = link.kind == .wifi
            ? CWWiFiClient.shared().interface(withName: link.interface)?.rssiValue()
            : nil
        return (link.kind.rawValue, rssi == 0 ? nil : rssi, link.interface)
    }

    static func resolve(_ values: [String: [String: Any]]) -> Self? {
        func link(service: String, device: String) -> Self? {
            // macOS assigns enN names to Wi-Fi, Ethernet and USB/PAN
            // tethering. Never guess Ethernet for an unknown tunnel device.
            guard device.hasPrefix("en"), device.count > 2, device.dropFirst(2).allSatisfy(\.isNumber),
                  let info = values["Setup:/Network/Service/\(service)/Interface"],
                  info["DeviceName"] as? String == device else { return nil }
            let hardware = info["Hardware"] as? String
            let name = info["UserDefinedName"] as? String ?? ""
            if hardware == "AirPort" { return Self(kind: .wifi, interface: device) }
            if name.localizedCaseInsensitiveContains("iPhone") || hardware == "iPhone" {
                return Self(kind: .iPhone, interface: device)
            }
            guard hardware == "Ethernet" || info["Type"] as? String == "Ethernet" else { return nil }
            return Self(kind: .ethernet, interface: device)
        }

        // Prefer a physical default route, including IPv6-only networks.
        for key in globals {
            guard let primary = values[key],
                  let service = primary["PrimaryService"] as? String,
                  let device = primary["PrimaryInterface"] as? String else { continue }
            if let active = link(service: service, device: device) { return active }
        }

        // A VPN may own both defaults. Follow macOS service order among
        // active, routed hardware links, excluding local-only adapters.
        let order = values[setup]?["ServiceOrder"] as? [String] ?? []
        for service in order {
            for family in ["IPv4", "IPv6"] {
                guard let state = values["State:/Network/Service/\(service)/\(family)"],
                      let router = state["Router"] as? String, !router.isEmpty,
                      let device = state["InterfaceName"] as? String else { continue }
                if let active = link(service: service, device: device) { return active }
            }
        }
        return nil
    }
}
