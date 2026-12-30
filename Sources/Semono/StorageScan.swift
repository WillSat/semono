import Darwin
import Foundation

struct StorageItem: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    var directory = false
    var logical: Int64 = 0
    var allocated: Int64? = 0
    var shared = false
    var partial = false
    var modified: Date?
    var stamp: StorageStamp?
    var hint: StorageHint?
    var issue: Issue?
    var duplicate: Int?
    var tagsDiffer = false
    enum Issue: String, Sendable {
        case protected = "受保护或由原应用管理"
        case inaccessible = "无法读取或身份已变化"
        case volume = "非本地卷或跨卷"
        case ignored = "已忽略"
        case linked = "硬链接已计入其他路径"
        case interrupted = "低电量或无法完成重复检测"
        case unsupported = "不支持的扫描范围"
    }

    mutating func add(_ child: Self) {
        logical += child.logical
        if let current = allocated, let bytes = child.allocated { allocated = current + bytes } else { allocated = nil }
        shared = shared || child.shared
        partial = partial || child.partial
    }
}

struct StorageReport: Sendable {
    let id = UUID()
    var items: [StorageItem] = []
    var emptyFiles = 0
    var total: StorageItem { items.last! }  // postorder, always includes the selected root
    private(set) var byParent: [String: [Int]] = [:]
    private(set) var folders: [String: Int] = [:]
    private(set) var skipped = 0

    mutating func index() throws {
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            if item.issue != nil { skipped += 1 }
            if item.directory { folders[item.url.path] = index }
            if index != items.count - 1 {
                byParent[item.url.deletingLastPathComponent().path, default: []].append(index)
            }
        }
    }
}

struct StorageScan {
    let root: URL
    let ignored: Set<URL>
    let duplicates: Bool
    private let now = Date()
    private var seen = Set<StorageFileID>()
    private var report = StorageReport()
    private var candidates = [Int64: [DuplicateFile]]()
    private var volume: dev_t?

    init(root: URL, ignored: Set<URL> = [], duplicates: Bool = false) {
        self.root = root
        self.ignored = ignored
        self.duplicates = duplicates
    }

    // Synchronous on a worker thread. Restore the thread policy before
    // returning it to the executor, including on cancellation.
    mutating func run() throws -> StorageReport {
        try Task.checkCancellation()
        try scan()
        try report.index()
        return report
    }

    private mutating func scan() throws {
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let old = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard old >= 0, setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            report.items = [StorageItem(url: root, allocated: nil, issue: .unsupported)]
            return
        }
        defer { setiopolicy_np(policy, IOPOL_SCOPE_THREAD, old) }
        var ancestor = URL(fileURLWithPath: "/", isDirectory: true)
        guard root.isFileURL, root.pathComponents.count > 1, !root.pathComponents.contains(".."),
            root.path != "/Users", root.path != StoragePolicy.home.path, root.path != "/Library",
            root.path != StoragePolicy.library?.path
        else {
            report.items = [StorageItem(url: root, allocated: nil, issue: .unsupported)]
            return
        }
        for component in root.pathComponents.dropFirst().dropLast() {
            ancestor.appendPathComponent(component, isDirectory: true)
            if StoragePolicy.protected(ancestor) {
                report.items = [StorageItem(url: root, allocated: nil, issue: .protected)]
                return
            }
            guard let info = Self.metadata(ancestor), info.st_mode & S_IFMT == S_IFDIR,
                let values = try? ancestor.resourceValues(forKeys: Self.keys),
                Self.safe(values, at: ancestor)
            else {
                report.items = [StorageItem(url: root, allocated: nil, issue: .inaccessible)]
                return
            }
        }
        _ = try visit(root, depth: 0, inProject: false)
        if duplicates { try DuplicateFile.compare(candidates, report: &report) }
    }

    static let keys: Set<URLResourceKey> = [
        .isAliasFileKey, .isPackageKey, .isUbiquitousItemKey, .volumeIsLocalKey,
        .totalFileAllocatedSizeKey, .mayShareFileContentKey,
    ]

    static func metadata(_ url: URL) -> stat? {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
            info.st_flags & UInt32(SF_DATALESS) == 0
        else { return nil }
        return info
    }

    static func safe(_ values: URLResourceValues, at url: URL) -> Bool {
        guard values.isAliasFile == false, values.isPackage == false,
            values.isUbiquitousItem != true, values.volumeIsLocal == true,
            !FileManager.default.isUbiquitousItem(at: url)
        else { return false }
        // Local provider replicas can have no ubiquitous-item flag.
        var names = [CChar](repeating: 0, count: 4096)
        let count = listxattr(url.path, &names, names.count, XATTR_NOFOLLOW)
        guard count >= 0 else { return false }
        return !names.prefix(count).split(separator: 0).contains {
            String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                .lowercased().hasPrefix("com.apple.fileprovider")
        }
    }

    private mutating func visit(_ url: URL, depth: Int, inProject: Bool) throws -> StorageItem {
        try Task.checkCancellation()
        var row = StorageItem(url: url, allocated: nil)
        defer { report.items.append(row) }
        guard StoragePolicy.contains(root, url) else {
            row.issue = .unsupported
            return row
        }
        guard !ignored.contains(where: { StoragePolicy.contains($0, url) }) else {
            row.issue = .ignored
            return row
        }
        if StoragePolicy.protected(url) {
            row.issue = .protected
            return row
        }
        guard depth < 256, let info = Self.metadata(url) else {
            row.issue = .inaccessible
            return row
        }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else {
            row.issue = .protected
            return row
        }
        guard let values = try? url.resourceValues(forKeys: Self.keys) else {
            row.issue = .inaccessible
            return row
        }
        if volume == nil { volume = info.st_dev }
        guard info.st_dev == volume, values.volumeIsLocal == true else {
            row.issue = .volume
            return row
        }
        guard Self.safe(values, at: url) else {
            if values.isPackage == true || values.isAliasFile == true {
                row.issue = .protected
            } else if values.isUbiquitousItem == true {
                row.issue = .protected
            } else {
                row.issue = .inaccessible
            }
            return row
        }
        guard seen.insert(StorageFileID(info)).inserted else {
            row.issue = .linked
            row.allocated = 0
            return row
        }
        row.stamp = StorageStamp(info)
        row.modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        let created = info.st_birthtimespec.tv_sec
        let birth = Double(created) + Double(info.st_birthtimespec.tv_nsec) / 1e9
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        let age =
            created > 0 && info.st_mtimespec.tv_sec > 0
            ? now.timeIntervalSince1970 - max(birth, modified) : -1
        if kind == S_IFDIR {
            row.directory = true
            guard let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
                let after = Self.metadata(url), StorageFileID(info) == StorageFileID(after)
            else {
                row.issue = .inaccessible
                return row
            }
            let names = Set(children.map(\.lastPathComponent))
            let project =
                inProject
                || !names.isDisjoint(with: [
                    ".git", "Package.swift", "package.json", "Cargo.toml", "pyproject.toml", "requirements.txt",
                ])
            row.allocated = 0
            var commonHint: StorageHint?
            for (offset, child) in children.enumerated() {
                let item = try autoreleasepool {
                    try visit(child, depth: depth + 1, inProject: project)
                }
                if offset == 0 { commonHint = item.hint } else if commonHint != item.hint { commonHint = nil }
                // Totals cover measured entries only. Skips are reported separately.
                if item.stamp?.movable != true || item.issue != nil { row.stamp?.movable = false }
                if item.issue == nil && item.modified != nil {
                    row.add(item)
                } else if item.issue != .linked {
                    row.partial = true
                }
            }
            if row.canTrash && (commonHint == .cache || commonHint == .log) { row.hint = commonHint }
        } else {
            row.logical = info.st_size
            row.allocated = values.totalFileAllocatedSize.map(Int64.init)
            row.shared = values.mayShareFileContent == true
            if info.st_size == 0 {
                report.emptyFiles += 1
                return row
            }
            if !inProject && row.stamp?.movable == true {
                row.hint = StorageHint.match(url, age: age)
            }
            if duplicates && !inProject && info.st_uid == getuid() && info.st_nlink == 1
                && !url.pathComponents.contains(where: { $0.hasPrefix(".") || $0.lowercased() == "library" })
                && [
                    "jpg", "jpeg", "heic", "png", "gif", "webp", "pdf", "mp4", "mov", "mp3", "wav", "zip", "rar", "7z",
                    "dmg", "iso", "txt", "bin",
                ]
                .contains(url.pathExtension.lowercased())
            {
                candidates[info.st_size, default: []].append(
                    DuplicateFile(index: report.items.count, url: url, info: info))
            }
        }
        return row
    }
}
