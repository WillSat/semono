import Foundation

/// A view of one immutable scan. Size is accumulated from leaves once, so
/// filtering keeps matching descendants inside their original directories.
struct StorageTreemap: Sendable {
    struct Focus: Equatable, Sendable {
        let folder: Int
        var start = 0
        var end: Int?
    }

    struct Tile: Sendable {
        let index: Int
        let frame: CGRect
        let depth: Int
        let bytes: Int64
        let zoom: Focus?
        var count = 1
        var expanded = false
        var suggestedCount = 0
    }

    let id = UUID()
    let report: StorageReport
    let weights: [Int64]
    let children: [Int: [Int]]
    var root: Focus { Focus(folder: report.items.count - 1) }

    init(report: StorageReport, logical: Bool, search: String) throws {
        self.report = report
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = report.items
        var weights = [Int64](repeating: 0, count: items.count)
        var children = [Int: [Int]]()
        // Scan order is postorder. Match a folder name by including its whole subtree.
        var include = [Bool](repeating: query.isEmpty, count: items.count)
        if !query.isEmpty {
            for i in items.indices.reversed() {
                try Task.checkCancellation()
                if !include[i] { include[i] = items[i].url.lastPathComponent.localizedCaseInsensitiveContains(query) }
                if include[i] && items[i].directory {
                    for j in report.byParent[items[i].url.path] ?? [] { include[j] = true }
                }
            }
        }
        for i in items.indices {
            try Task.checkCancellation()
            let item = items[i]
            if item.directory {
                let indexes = (report.byParent[item.url.path] ?? []).filter { weights[$0] > 0 }
                weights[i] = indexes.reduce(0) { $0 + weights[$1] }
                if !indexes.isEmpty {
                    children[i] = indexes.sorted { weights[$0] == weights[$1] ? $0 < $1 : weights[$0] > weights[$1] }
                }
            } else if include[i] && item.issue != .linked && item.modified != nil {
                weights[i] = max(0, logical ? item.logical : item.allocated ?? 0)
            }
        }
        self.weights = weights
        self.children = children
    }

    func weight(of focus: Focus) -> Int64 {
        guard let end = focus.end, let list = children[focus.folder] else { return weights[focus.folder] }
        return list[focus.start..<end].reduce(0) { $0 + weights[$1] }
    }

    // A group tile's index identifies its container, never a deletion target.
    func members(of tile: Tile) -> [Int] {
        guard tile.count > 1 else { return [tile.index] }
        guard let focus = tile.zoom, let end = focus.end, let list = children[focus.folder],
            focus.start >= 0, end <= list.count, end - focus.start == tile.count
        else { return [] }
        return Array(list[focus.start..<end])
    }

    func tiles(in bounds: CGRect, focus: Focus) -> [Tile] {
        var result = [Tile]()
        fill(bounds, focus: focus, depth: 0, into: &result)
        return result
    }

    /// Squarify sorted siblings along the shorter edge. A folder's header
    /// stays exposed as a zoom target even when its children fill the body.
    private func fill(_ bounds: CGRect, focus: Focus, depth: Int, into tiles: inout [Tile]) {
        guard bounds.width >= 1, bounds.height >= 1,
            let siblings = children[focus.folder], siblings.indices.contains(focus.start)
        else { return }
        let endIndex = focus.end ?? siblings.count
        let total = weight(of: focus)
        guard total > 0 else { return }
        let scale = bounds.width * bounds.height / CGFloat(total)
        var entries = [(index: Int, bytes: Int64, count: Int)]()
        var remaining = total
        for i in focus.start..<endIndex {
            let index = siblings[i]
            let bytes = weights[index]
            // Group dense tails into bounded ranges. Every zoom strictly
            // reduces the range, even with a million equal-sized files.
            if i + 1 < endIndex && CGFloat(bytes) * scale < 240 {
                let groups = min(32, max(i == focus.start ? 2 : 1, Int(CGFloat(remaining) * scale / 4800)))
                let stride = (endIndex - i + groups - 1) / groups
                for j in Swift.stride(from: i, to: endIndex, by: stride) {
                    let limit = min(endIndex, j + stride)
                    let sum = siblings[j..<limit].reduce(Int64(0)) { $0 + weights[$1] }
                    entries.append((limit == j + 1 ? siblings[j] : j, sum, limit - j))
                }
                break
            }
            entries.append((index, bytes, 1))
            remaining -= bytes
        }

        var rect = bounds
        var start = 0
        while start < entries.count && rect.width > 0 && rect.height > 0 {
            let vertical = rect.width >= rect.height
            let side = min(rect.width, rect.height)
            let largest = CGFloat(entries[start].bytes) * scale
            var end = start
            var area: CGFloat = 0
            var worst = CGFloat.infinity
            while end < entries.count {
                let smallest = CGFloat(entries[end].bytes) * scale
                let thickness = (area + smallest) / side
                let ratio = max(largest / (thickness * thickness), thickness * thickness / smallest)
                if ratio > worst { break }
                area += smallest
                worst = ratio
                end += 1
            }
            let thickness = end == entries.count ? max(rect.width, rect.height) : area / side
            var offset: CGFloat = 0
            for i in start..<end {
                let entry = entries[i]
                let length = i == end - 1 ? side - offset : side * CGFloat(entry.bytes) * scale / area
                let frame =
                    vertical
                    ? CGRect(x: rect.minX, y: rect.minY + offset, width: thickness, height: length)
                    : CGRect(x: rect.minX + offset, y: rect.minY, width: length, height: thickness)
                offset += length
                if entry.count > 1 {
                    let group = siblings[entry.index..<(entry.index + entry.count)]
                    let suggested = group.count { report.items[$0].suggestion != nil }
                    tiles.append(
                        Tile(
                            index: focus.folder, frame: frame, depth: depth, bytes: entry.bytes,
                            zoom: Focus(folder: focus.folder, start: entry.index, end: entry.index + entry.count),
                            count: entry.count, suggestedCount: suggested))
                    continue
                }
                let folder = children[entry.index] != nil
                let expand = folder && depth < 6 && frame.width >= 86 && frame.height >= 65
                tiles.append(
                    Tile(
                        index: entry.index, frame: frame, depth: depth, bytes: entry.bytes,
                        zoom: folder ? Focus(folder: entry.index) : nil, expanded: expand,
                        suggestedCount: report.items[entry.index].suggestion == nil ? 0 : 1))
                if expand {
                    let body = CGRect(
                        x: frame.minX + 2, y: frame.minY + 19, width: frame.width - 4, height: frame.height - 21)
                    fill(body, focus: Focus(folder: entry.index), depth: depth + 1, into: &tiles)
                }
            }
            rect = rect.divided(atDistance: thickness, from: vertical ? .minXEdge : .minYEdge).remainder
            start = end
        }
    }
}
