import Foundation

struct StorageStamp: Equatable, Sendable {
    let id: StorageFileID
    let size: Int64
    let modified, modifiedNS, changed, changedNS: Int
    var movable: Bool

    init(_ info: stat) {
        id = StorageFileID(info)
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        modifiedNS = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNS = info.st_ctimespec.tv_nsec
        movable =
            info.st_uid == getuid() && (info.st_mode & S_IFMT == S_IFDIR || info.st_nlink == 1)
            && info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) == 0
    }
}

extension StorageItem {
    var canTrash: Bool { stamp?.movable == true && issue == nil && !partial }

    var suggestion: StorageHint? {
        guard canTrash else { return nil }
        if let duplicate { return .duplicate(duplicate, tagsDiffer) }
        return hint
    }
}

enum StorageTrash {
    enum Failure: Error { case stale, denied }

    // Input is the full scan, never the filtered or zoomed view. A directory
    // includes every child, even those that were too small to draw.
    static func move(
        _ index: Int, in report: StorageReport,
        trash: (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) throws {
        guard report.items.indices.contains(index), index != report.items.count - 1 else { throw Failure.denied }
        let target = report.items[index]
        let root = report.total.url
        guard target.canTrash, StoragePolicy.contains(root, target.url),
            !StoragePolicy.protected(target.url), target.url.path != root.path
        else { throw Failure.denied }
        let accessScope = root.startAccessingSecurityScopedResource()
        defer { if accessScope { root.stopAccessingSecurityScopedResource() } }

        func sameParents() -> Bool {
            var parent = target.url.deletingLastPathComponent()
            while StoragePolicy.contains(root, parent) {
                guard let i = report.folders[parent.path], let info = StorageScan.metadata(parent),
                    info.st_mode & S_IFMT == S_IFDIR, report.items[i].stamp?.id == StorageFileID(info),
                    !StoragePolicy.protected(parent)
                else { return false }
                if parent.path == root.path { return true }
                parent.deleteLastPathComponent()
            }
            return false
        }

        guard sameParents() else { throw Failure.stale }
        var scan = StorageScan(root: target.url)
        let fresh = try scan.run()
        guard fresh.total.canTrash, fresh.total.stamp == target.stamp else { throw Failure.stale }
        var stack = [index]
        var expected = [String: StorageStamp]()
        while let i = stack.popLast() {
            try Task.checkCancellation()
            let item = report.items[i]
            guard item.canTrash, let stamp = item.stamp else { throw Failure.denied }
            expected[item.url.path] = stamp
            if item.directory { stack.append(contentsOf: report.byParent[item.url.path] ?? []) }
        }
        guard expected.count == fresh.items.count,
            fresh.items.allSatisfy({ $0.canTrash && expected[$0.url.path] == $0.stamp })
        else { throw Failure.stale }

        var coordination: NSError?
        var result: Result<Void, Error> = .failure(Failure.stale)
        NSFileCoordinator().coordinate(writingItemAt: target.url, options: .forMoving, error: &coordination) { url in
            result = Result {
                try Task.checkCancellation()
                guard url.path == target.url.path, sameParents(),
                    let info = StorageScan.metadata(url), StorageStamp(info) == target.stamp
                else { throw Failure.stale }
                try trash(target.url)
            }
        }
        if let coordination { throw coordination }
        try result.get()
    }
}
