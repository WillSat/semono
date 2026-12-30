import Foundation

enum StoragePolicy {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    static let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first

    static func contains(_ root: URL, _ item: URL) -> Bool {
        item.pathComponents.starts(with: root.pathComponents) && !item.pathComponents.contains("..")
    }

    // Evaluate each ancestor too, including when a protected subtree was
    // selected directly in the open panel.
    static func protected(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if url.pathComponents.count == 2
            && ["system", "private", "usr", "bin", "sbin", "etc", "var", "tmp", "dev", "opt", "cores", "volumes"]
                .contains(name)
        {
            return true
        }
        if [".spotlight-v100", ".fseventsd", ".documentrevisions-v100", ".trashes"].contains(name) {
            return true
        }
        if [".ssh", ".gnupg", ".aws", ".kube", ".docker", "keychains", "mobiledevice"].contains(name) {
            return true
        }
        if [".codex", ".claude"].contains(name) { return true }
        if ["cloudstorage", "mobile documents", "desktop", "documents", "dropbox", "onedrive", "google drive"].contains(
            name)
            || name.hasPrefix("onedrive - ") || ext == "icloud"
        {
            return true
        }
        if name == ".ds_store" || name.hasPrefix("._") { return true }
        if ["vmwarevm", "pvm", "utm", "vmdk", "qcow2", "vhdx", "vdi", "vmsn", "vmem", "vmsd"].contains(ext) {
            return true
        }
        if url.deletingLastPathComponent().lastPathComponent.lowercased() == ".build",
            ["checkouts", "repositories", "plugins"].contains(name)
        {
            return true
        }
        if [
            ".git", ".svn", ".hg", "package-lock.json", "pnpm-lock.yaml", "package.resolved", "npm-shrinkwrap.json",
            ".npmrc",
        ].contains(name)
            || name.hasPrefix(".env") || ["lock", "pem", "key", "p12", "mobileprovision", "cer", "pfx"].contains(ext)
        {
            return true
        }
        if ["cookies", "login data", "local storage", "indexeddb", "service worker", "session storage", "webstorage"]
            .contains(name)
        {
            return true
        }
        if [
            "db", "sqlite", "sqlite3", "db-shm", "db-wal", "sqlite-shm", "sqlite-wal", "sqlite3-shm", "sqlite3-wal",
            "db-journal", "sqlite-journal", "sqlite3-journal", "realm", "db3", "mdb", "leveldb",
        ].contains(ext) {
            return true
        }
        if ["launchdaemons", "privilegedhelpertools", "systemextensions", "extensions"].contains(name) {
            return true
        }
        if name == "launchagents" {
            return true
        }
        if name == "containers" { return true }
        if name == "group containers" { return true }
        if name == "messages" { return true }
        if ext == "photoslibrary" { return true }
        if ext == "app" { return true }
        if ["bundle", "framework", "appex", "plugin", "xcodeproj", "xcworkspace", "rtfd", "sparsebundle"].contains(ext)
        {
            return true
        }
        if name == ".trash" { return true }
        if name == "mail" { return true }
        let path = url.path.lowercased()
        if path == "/library/logs" { return true }
        if path == "/library/caches" { return true }
        return managed.contains { path.hasSuffix("/" + $0) }
    }

    private static let managed = [
        "mobilesync/backup", "developer/coresimulator",
        "xcode/archives", ".gradle/caches",
        ".cache/huggingface", ".ollama/models", ".lmstudio/models",
        "caches/google/chrome", "caches/microsoft edge",
        "caches/firefox/profiles", "caches/com.apple.safari",
        "caches/pip", ".npm", "application support/steam",
    ]

}

// Hints describe why a file may be worth reviewing. They never grant
// permission to move it, and size alone never qualifies.
enum StorageHint: Sendable, Equatable {
    case installer, unfinished, log, cache
    case duplicate(Int, Bool)

    static func match(_ url: URL, age: TimeInterval) -> Self? {
        let days = age / 86400
        let ext = url.pathExtension.lowercased()
        if let downloads = StoragePolicy.downloads, StoragePolicy.contains(downloads, url) {
            if days >= 30, ["dmg", "pkg", "ipsw"].contains(ext) { return .installer }
            if days >= 7, ["crdownload", "part", "download"].contains(ext) { return .unfinished }
        }
        guard let library = StoragePolicy.library else { return nil }
        if days >= 14, StoragePolicy.contains(library.appendingPathComponent("Logs"), url),
            ["log", "ips", "crash"].contains(ext)
                || url.lastPathComponent.wholeMatch(of: /.+\.log\.[1-9][0-9]*(?:\.gz)?/) != nil
        {
            return .log
        }
        if days >= 30, StoragePolicy.contains(library.appendingPathComponent("Caches"), url) { return .cache }
        return nil
    }

    func reason(_ zh: Bool) -> String {
        switch self {
        case .installer: zh ? "安装包已超过 30 天，确认无需留存" : "Installer over 30 days old. Check whether you need it."
        case .unfinished: zh ? "下载已停留 7 天，确认无需续传" : "Partial download over 7 days old. Check for pending transfers."
        case .log: zh ? "日志已超过 14 天，确认无需排障" : "Log over 14 days old. Check for diagnostic use."
        case .cache:
            zh ? "缓存已超过 30 天，关闭应用并确认可重建" : "Cache over 30 days old. Close its app and verify it can be rebuilt."
        case .duplicate(let group, let differs):
            (zh ? "重复文件第 \(group) 组，至少保留一份" : "Duplicate group \(group). Keep at least one copy.")
                + (differs ? (zh ? "，元数据有差异" : " Metadata differs.") : "")
        }
    }
}
