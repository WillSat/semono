import AppKit
import Testing

@testable import Semono

struct StorageTests {
    @Test func protectionAndAge() throws {
        let base = URL(fileURLWithPath: "/Users/a/Dev")
        #expect(!StoragePolicy.contains(base, URL(fileURLWithPath: "/Users/a/Developer")))
        for name in [
            ".env.local", ".codex", ".ssh", "Cookies", "snapshot.vmdk", "A.photoslibrary", "foo.sqlite-wal",
            "CloudStorage",
        ] {
            #expect(StoragePolicy.protected(base.appendingPathComponent(name)))
        }
        let downloads = try #require(StoragePolicy.downloads)
        let installer = downloads.appendingPathComponent("App.dmg")
        #expect(StorageHint.match(installer, age: 30 * 86400) == .installer)
        #expect(StorageHint.match(installer, age: 30 * 86400 - 1) == nil)
        #expect(StorageHint.match(downloads.appendingPathComponent("image.jpg"), age: 50 * 86400) == nil)
        #expect(StorageHint.match(downloads.appendingPathComponent("x.part"), age: 7 * 86400) == .unfinished)
        let library = try #require(StoragePolicy.library)
        #expect(StorageHint.match(library.appendingPathComponent("Logs/a/app.log.1.gz"), age: 14 * 86400) == .log)
        #expect(StorageHint.match(library.appendingPathComponent("Caches/a/image.png"), age: 30 * 86400) == .cache)
        #expect(StorageHint.match(library.appendingPathComponent("Caches/a/image.png"), age: -1) == nil)
    }

    @Test func trashBindsOneRealItemAndRefusesChangedSubtrees() throws {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(
            "SemonoTest-" + UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        let file = folder.appendingPathComponent("sample.txt")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("one".utf8).write(to: file)
        var scan = StorageScan(root: root)
        let report = try scan.run()
        let leaf = try #require(report.items.firstIndex { $0.url == file })
        let parent = try #require(report.folders[folder.path])
        var calls = [URL]()
        try StorageTrash.move(leaf, in: report) { calls.append($0) }
        try StorageTrash.move(parent, in: report) { calls.append($0) }
        #expect(calls == [file, folder])
        try Data("changed".utf8).write(to: file)
        for index in [leaf, parent, report.items.count - 1] {
            #expect(throws: StorageTrash.Failure.self) {
                try StorageTrash.move(index, in: report) { calls.append($0) }
            }
        }
        #expect(calls.count == 2)
        try Data().write(to: folder.appendingPathComponent(".env"))
        var next = StorageScan(root: root)
        let incomplete = try next.run()
        let protectedIndex = try #require(incomplete.folders[folder.path])
        #expect(!incomplete.items[protectedIndex].canTrash)
    }

    @Test func isolatedScan() throws {
        // /private/tmp is itself protected. Use an isolated local test folder.
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(
            "SemonoTest-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func path(_ name: String) -> URL { root.appendingPathComponent(name) }
        for name in ["first.txt", "second.txt", "third.txt", "hard.txt"] {
            try Data((name == "third.txt" ? "XYZ" : "ABC").utf8).write(to: path(name))
        }
        try fm.linkItem(at: path("hard.txt"), to: path("alias.txt"))
        try fm.createSymbolicLink(at: path("redirect"), withDestinationURL: path(".ssh"))
        for name in [".ssh", "Ignore", "Photos.photoslibrary", "Example.app"] {
            try fm.createDirectory(at: path(name), withIntermediateDirectories: false)
            try Data("secret".utf8).write(to: path(name + "/inside.txt"))
        }
        var scan = StorageScan(root: root, ignored: [path("Ignore")])
        let report = try scan.run()
        #expect(report.total.logical == 12)
        #expect(report.items.filter { $0.issue == .linked }.count == 1)
        #expect(!report.items.contains { $0.url.lastPathComponent == "inside.txt" || $0.duplicate != nil })
        #expect(report.byParent[root.path]?.count == 10)
        var sub = StorageScan(root: path(".ssh/inside.txt"))
        #expect(try sub.run().total.issue == .protected)
        var compare = StorageScan(root: root, ignored: [path("Ignore")], duplicates: true)
        let result = try compare.run()
        if !ProcessInfo.processInfo.isLowPowerModeEnabled {
            let map = try StorageTreemap(report: result, logical: true, search: "")
            let tiles = map.tiles(in: CGRect(x: 0, y: 0, width: 600, height: 300), focus: map.root)
            let marked = tiles.filter { $0.suggestedCount > 0 }
            #expect(marked.count == 2)
            #expect(marked.allSatisfy { result.items[$0.index].duplicate != nil })
            let grouped = map.tiles(in: CGRect(x: 0, y: 0, width: 20, height: 20), focus: map.root)
            #expect(grouped.reduce(0) { $0 + $1.suggestedCount } == 2)
            #expect(
                Set(result.items.filter { $0.duplicate != nil }.map { $0.url.lastPathComponent }) == [
                    "first.txt", "second.txt",
                ])
        }
        #expect(result.total.partial)
        #expect(!result.total.canTrash)
        #expect(result.skipped >= 6)
    }

    @Test func restrictedScopeIsUnknown() throws {
        var scan = StorageScan(root: URL(fileURLWithPath: "/private/tmp"))
        let result = try scan.run()
        #expect(result.total.allocated == nil)
        #expect(result.total.issue == .protected)
        #expect(result.skipped == 1)
    }

    @Test @MainActor func consistentFontFallback() {
        let missing = HUDSystemFont.choice(SettingsStore.Defaults.fontName, size: 17) { _, _ in nil }
        #expect(missing.font == HUDSystemFont.resolve(HUDSystemFont.bold.rawValue, size: 17))
        #expect(missing.label == "PT Mono Bold → SF Mono Bold")
        let custom = HUDSystemFont.choice("UserFont") { _, _ in nil }
        #expect(custom.label == "UserFont → SF Mono Medium")
        let installed = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        #expect(HUDSystemFont.choice("UserFont") { _, _ in installed }.font == installed)
        #expect(HUDSystemFont.resolve(HUDSystemFont.departure, size: 13).fontName == HUDSystemFont.departure)
        let names = SettingsStore.shared.availableFonts.map(\.name)
        #expect(names.contains(SettingsStore.shared.fontName))
        #expect(names.filter { $0 == HUDSystemFont.preferred }.count == 1)
    }
}
