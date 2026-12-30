import Foundation
import Testing

@testable import Semono

struct StorageTreemapTests {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
    let root = URL(fileURLWithPath: "/sample", isDirectory: true)

    func example() throws -> StorageReport {
        let sub = root.appendingPathComponent("Projects", isDirectory: true)
        var report = StorageReport()
        report.items = [
            StorageItem(url: sub.appendingPathComponent("a.txt"), logical: 2, allocated: 10, modified: Date()),
            StorageItem(url: sub.appendingPathComponent("b.txt"), logical: 3, allocated: 30, modified: Date()),
            StorageItem(url: sub, directory: true, logical: 5, allocated: 40, modified: Date()),
            StorageItem(url: root.appendingPathComponent("video.mov"), logical: 15, allocated: 60, modified: Date()),
            StorageItem(url: root.appendingPathComponent("blocked"), allocated: nil, issue: .inaccessible),
            StorageItem(url: root, directory: true, logical: 20, allocated: 100, modified: Date()),
        ]
        try report.index()
        return report
    }

    @Test func areasAndNesting() throws {
        let map = try StorageTreemap(report: example(), logical: false, search: "")
        let tiles = map.tiles(in: bounds, focus: map.root)
        let top = tiles.filter { $0.depth == 0 }
        #expect(top.count == 2)
        #expect(top.map(\.bytes) == [60, 40])
        #expect(!top[0].frame.intersects(top[1].frame))
        #expect(abs(top[0].frame.width * top[0].frame.height - bounds.width * bounds.height * 0.6) < 0.01)
        let folder = top[1]
        #expect(folder.expanded)
        #expect(tiles.filter { $0.depth == 1 && folder.frame.contains($0.frame) }.count == 2)
        let focus = try #require(folder.zoom)
        #expect(map.tiles(in: bounds, focus: focus).map(\.bytes) == [30, 10])
    }

    @Test func filterAndSizeMode() throws {
        let report = try example()
        for (filter, expected) in [("", 20), ("projects", 5), ("B.TXT", 3), ("missing", 0)] {
            let map = try StorageTreemap(report: report, logical: true, search: filter)
            #expect(map.weight(of: map.root) == Int64(expected))
        }
    }

    @Test func denseTailsKeepAllBytes() throws {
        var report = StorageReport()
        for i in 0..<10000 {
            report.items.append(
                StorageItem(url: root.appendingPathComponent("\(i)"), logical: 1, allocated: 1, modified: Date()))
        }
        report.items.append(StorageItem(url: root, directory: true, logical: 10000, allocated: 10000, modified: Date()))
        try report.index()
        let map = try StorageTreemap(report: report, logical: false, search: "")
        let tiles = map.tiles(in: bounds, focus: map.root)
        #expect(tiles.count <= 32)
        #expect(tiles.reduce(0) { $0 + $1.bytes } == 10000)
        let members = tiles.flatMap { map.members(of: $0) }
        #expect(members.count == 10000)
        #expect(Set(members) == Set(0..<10000))
        #expect(!members.contains(map.root.folder))
        for tile in tiles {
            let zoom = try #require(tile.zoom)
            #expect(map.weight(of: zoom) == tile.bytes)
            #expect(map.tiles(in: bounds, focus: zoom).count == tile.count)
        }
    }
}
