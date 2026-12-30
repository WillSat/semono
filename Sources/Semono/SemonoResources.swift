import Foundation

enum SemonoResources {
    static func url(_ name: String, _ ext: String) -> URL? {
        // build.sh copies resources directly. Bundle.module traps if its
        // SwiftPM bundle is missing, so never probe it inside the shipped app.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: name, withExtension: ext)
        }
        return Bundle.module.url(forResource: name, withExtension: ext)
    }
}
