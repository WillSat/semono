import CryptoKit
import Foundation

struct StorageFileID: Hashable {
    let volume: dev_t
    let inode: ino_t
    init(_ info: stat) {
        volume = info.st_dev
        inode = info.st_ino
    }
}

struct DuplicateFile {
    let index: Int
    let url: URL
    let info: stat
    private static let chunk = 512 * 1024

    private func matches(_ current: stat) -> Bool {
        StorageFileID(info) == StorageFileID(current) && current.st_nlink == 1 && current.st_size == info.st_size
            && current.st_flags & UInt32(SF_DATALESS) == 0 && current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec
            && current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
            && current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec
            && current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec
    }

    private func read<T>(_ body: (FileHandle) throws -> T) throws -> T {
        try Self.check()
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var current = stat()
        guard fstat(fd, &current) == 0, matches(current),
            fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0) == -1, errno == ENOATTR
        else { throw CocoaError(.fileReadUnknown) }
        let result = try body(handle)
        guard fstat(fd, &current) == 0, matches(current),
            let latest = StorageScan.metadata(url), matches(latest)
        else { throw CocoaError(.fileReadUnknown) }
        return result
    }

    private static func check() throws {
        try Task.checkCancellation()
        if ProcessInfo.processInfo.isLowPowerModeEnabled { throw CocoaError(.userCancelled) }
    }

    private func digest() throws -> SHA256.Digest {
        try read { file in
            var hash = SHA256()
            while true {
                try Self.check()
                guard let data = try file.read(upToCount: Self.chunk), !data.isEmpty else { break }
                hash.update(data: data)
            }
            guard try file.offset() == info.st_size else { throw CocoaError(.fileReadUnknown) }
            return hash.finalize()
        }
    }

    private func equals(_ other: Self) throws -> Bool {
        try read { first in
            try other.read { second in
                while true {
                    try Self.check()
                    let data = try first.read(upToCount: Self.chunk)
                    guard try second.read(upToCount: Self.chunk) == data else { return false }
                    if data?.isEmpty != false { return try first.offset() == info.st_size }
                }
            }
        }
    }

    static func compare(_ sizes: [Int64: [Self]], report: inout StorageReport) throws {
        var group = 0
        for files in sizes.values where files.count > 1 {
            var sources = [SHA256.Digest: Self]()
            for file in files {
                try Task.checkCancellation()
                do {
                    let hash = try file.digest()
                    guard let first = sources[hash] else {
                        sources[hash] = file
                        continue
                    }
                    guard try first.equals(file) else { continue }
                    let tags = try first.url.resourceValues(forKeys: [.tagNamesKey]).tagNames
                    let otherTags = try file.url.resourceValues(forKeys: [.tagNamesKey]).tagNames
                    if report.items[first.index].duplicate == nil {
                        group += 1
                        report.items[first.index].duplicate = group
                    }
                    report.items[file.index].duplicate = report.items[first.index].duplicate
                    if tags != otherTags || first.info.st_mode != file.info.st_mode
                        || first.info.st_mtimespec.tv_sec != file.info.st_mtimespec.tv_sec
                    {
                        report.items[first.index].tagsDiffer = true
                        report.items[file.index].tagsDiffer = true
                    }
                } catch {
                    try Task.checkCancellation()
                    report.items[file.index].issue = .interrupted
                }
            }
        }
    }
}
