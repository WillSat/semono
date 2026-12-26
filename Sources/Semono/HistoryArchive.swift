import Foundation
import SQLite3
import os

/// One token per query. Never interrupt another reader or a queued write
/// on the same connection when a selection changes.
final class HistoryReadToken: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    func cancel() { cancelled.withLock { $0 = true } }
    var isCancelled: Bool { cancelled.withLock { $0 } }
}

struct HistoryRecord: Sendable {
    let metric: MonitorMetric
    var bucket: MonitorBucket
}

enum HistoryTier: Int, Sendable {
    case day = 600
    case halfYear = 3600

    func cutoff(at date: Date) -> Date {
        switch self {
        case .day: date.addingTimeInterval(-86400)
        case .halfYear: Calendar(identifier: .gregorian).date(byAdding: .month, value: -6, to: date)!
        }
    }
}

/// All SQLite access, including opening the file and checkpointing, is confined
/// to this serial queue. A read enqueued after a write always sees that batch.
final class HistoryArchive: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.semono.app.history", qos: .utility)
    private let database: HistoryDatabase
    private var retry: [HistoryRecord] = []
    private static let log = Logger(subsystem: "com.semono.app", category: "history")

    init(url: URL = URL.applicationSupportDirectory
        .appending(path: "com.semono.app/history-v1.sqlite")) {
        database = HistoryDatabase(url: url)
    }

    func submit(_ records: [HistoryRecord], at date: Date, wait: Bool) {
        if !records.isEmpty || wait {
            Self.queue.async { [self] in
                retry.append(contentsOf: records)
                guard !retry.isEmpty else { return }
                do {
                    try database.save(retry, at: date)
                    retry.removeAll(keepingCapacity: true)
                } catch {
                    // Bound the backlog even on a permanently full or read-only disk.
                    if retry.count > 144 * MonitorMetric.allCases.count {
                        retry = Array(retry.suffix(144 * MonitorMetric.allCases.count))
                    }
                    Self.log.error("History write failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        if wait { Self.waitForPendingWork() }
    }

    // Keep the last-connection WAL checkpoint off the main thread too.
    static func waitForPendingWork() { queue.sync {} }

    func close(wait: Bool) {
        Self.queue.async { [self] in database.close() }
        if wait { Self.waitForPendingWork() }
    }

    func read(_ tier: HistoryTier, metric: MonitorMetric? = nil, since: Date? = nil, at date: Date,
              token: HistoryReadToken? = nil, completion: @escaping @Sendable (Result<[HistoryRecord], Error>) -> Void) {
        Self.queue.async { [self] in
            completion(Result { try database.load(tier, metric: metric, since: since, at: date, token: token) })
        }
    }
}

/// The primary key orders rows by age within each tier. Weekly expiration
/// needs two contiguous index ranges and no secondary indexes or VACUUM.
final class HistoryDatabase {
    private let url: URL
    private var connection: OpaquePointer?
    private var cleanupDue: Date?
    private(set) var cleanupCount = 0

    init(url: URL) { self.url = url }
    deinit { close() }

    func close() {
        if let connection { sqlite3_close(connection) }
        connection = nil
    }

    private struct Failure: Error {
        let message: String
    }

    private func requireOK(_ status: Int32, expected: Int32 = SQLITE_OK) throws {
        guard status == expected else {
            throw Failure(message: String(cString: sqlite3_errmsg(connection)))
        }
    }

    private func execute(_ sql: String) throws {
        try requireOK(sqlite3_exec(connection, sql, nil, nil, nil))
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var pointer: OpaquePointer?
        try requireOK(sqlite3_prepare_v2(connection, sql, -1, &pointer, nil))
        guard let pointer else { throw Failure(message: "Missing history statement") }
        return pointer
    }

    private func open() throws {
        guard connection == nil else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try requireOK(sqlite3_open_v2(url.path, &connection,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil))
            sqlite3_busy_timeout(connection, 500)
            try execute("""
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=FULL;
                PRAGMA cache_size=-512;
                CREATE TABLE IF NOT EXISTS samples (
                    step INTEGER, stamp INTEGER, metric INTEGER,
                    first REAL, last REAL, low REAL, high REAL, total REAL, n INTEGER,
                    PRIMARY KEY(step,stamp,metric)
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS maintenance (id INTEGER PRIMARY KEY, cleaned INTEGER);
                """)
            let query = try statement("SELECT cleaned FROM maintenance WHERE id=1")
            defer { sqlite3_finalize(query) }
            let status = sqlite3_step(query)
            if status == SQLITE_ROW {
                cleanupDue = Date(timeIntervalSince1970: sqlite3_column_double(query, 0) + 604800)
            } else { try requireOK(status, expected: SQLITE_DONE) }
        } catch {
            sqlite3_close(connection)
            connection = nil
            throw error
        }
    }

    func save(_ records: [HistoryRecord], at date: Date) throws {
        let records = records.filter { $0.metric.savesHistory }
        guard !records.isEmpty else { return }
        try open()
        let insert = try statement("""
            INSERT INTO samples VALUES (?,?,?,?,?,?,?,?,?)
            ON CONFLICT(step,stamp,metric) DO UPDATE SET
              first=min(first,excluded.first), last=max(last,excluded.last),
              low=min(low,excluded.low), high=max(high,excluded.high),
              total=total+excluded.total, n=n+excluded.n
            """)
        defer { sqlite3_finalize(insert) }
        try execute("BEGIN IMMEDIATE")
        do {
            for step in [HistoryTier.day.rawValue, HistoryTier.halfYear.rawValue] {
                for record in records {
                    let b = record.bucket
                    sqlite3_reset(insert)
                    sqlite3_bind_int(insert, 1, Int32(step))
                    sqlite3_bind_int64(insert, 2, Int64(Int(b.start) / step * step))
                    sqlite3_bind_int(insert, 3, Int32(record.metric.rawValue))
                    sqlite3_bind_double(insert, 4, b.start)
                    sqlite3_bind_double(insert, 5, b.end)
                    sqlite3_bind_double(insert, 6, b.minimum)
                    sqlite3_bind_double(insert, 7, b.maximum)
                    sqlite3_bind_double(insert, 8, b.sum)
                    sqlite3_bind_int64(insert, 9, Int64(b.count))
                    try requireOK(sqlite3_step(insert), expected: SQLITE_DONE)
                }
            }
            let cleanup = cleanupDue.map { date >= $0 } ?? true
            if cleanup {
                for tier in [HistoryTier.day, .halfYear] {
                    let first = Int(tier.cutoff(at: date).timeIntervalSince1970) / tier.rawValue * tier.rawValue
                    try execute("DELETE FROM samples WHERE step=\(tier.rawValue) AND stamp<\(first)")
                }
                try execute("INSERT OR REPLACE INTO maintenance VALUES (1,\(Int(date.timeIntervalSince1970)))")
            }
            try execute("COMMIT")
            if cleanup {
                cleanupDue = date.addingTimeInterval(604800)
                cleanupCount += 1
            }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func load(_ tier: HistoryTier, metric: MonitorMetric? = nil, since: Date? = nil, at date: Date,
              token: HistoryReadToken? = nil) throws -> [HistoryRecord] {
        if token?.isCancelled == true { throw CancellationError() }
        if let metric, !metric.savesHistory { return [] }
        if connection == nil && !FileManager.default.fileExists(atPath: url.path) { return [] }
        try open()
        if let token {
            sqlite3_progress_handler(connection, 1000, { ptr in
                guard let ptr else { return 0 }
                return Unmanaged<HistoryReadToken>.fromOpaque(ptr).takeUnretainedValue().isCancelled ? 1 : 0
            }, Unmanaged.passUnretained(token).toOpaque())
        }
        defer {
            if let token {
                withExtendedLifetime(token) { sqlite3_progress_handler(connection, 0, nil, nil) }
            }
        }
        let start = max(tier.cutoff(at: date), since ?? .distantPast).timeIntervalSince1970
        let end = date.timeIntervalSince1970
        let query = try statement("""
            SELECT metric,first,last,low,high,total,n FROM samples
            WHERE step=? AND stamp BETWEEN ? AND ? \(metric == nil ? "" : "AND metric=?")
            ORDER BY stamp,metric
            """)
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int(query, 1, Int32(tier.rawValue))
        sqlite3_bind_int64(query, 2, Int64(Int(start) / tier.rawValue * tier.rawValue))
        sqlite3_bind_int64(query, 3, Int64(end))
        if let metric { sqlite3_bind_int(query, 4, Int32(metric.rawValue)) }
        var records: [HistoryRecord] = []
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_INTERRUPT { throw CancellationError() }
            if status == SQLITE_DONE { return records }
            try requireOK(status, expected: SQLITE_ROW)
            guard let key = MonitorMetric(rawValue: Int(sqlite3_column_int(query, 0))), key.savesHistory else { continue }
            let b = MonitorBucket(start: sqlite3_column_double(query, 1), end: sqlite3_column_double(query, 2),
                                  minimum: sqlite3_column_double(query, 3), maximum: sqlite3_column_double(query, 4),
                                  sum: sqlite3_column_double(query, 5), count: Int(sqlite3_column_int64(query, 6)))
            guard b.start >= 0, b.end >= b.start, b.end >= start, b.end <= end, b.count > 0,
                  b.sum.isFinite, b.minimum.isFinite, b.maximum.isFinite else { continue }
            records.append(HistoryRecord(metric: key, bucket: b))
        }
    }
}
