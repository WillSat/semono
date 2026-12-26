import CoreGraphics

package enum DisplayState {
    package static func displayIsAwake() -> Bool {
        // An external display can remain active with the lid closed.
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else {
            return CGDisplayIsActive(CGMainDisplayID()) != 0
        }
        guard count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
            return CGDisplayIsActive(CGMainDisplayID()) != 0
        }
        return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
    }
}
