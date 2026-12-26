#if DEBUG || SEMONO_POWERLOG
import Foundation
import SQLite3

/// Powerlog has no stable schema. A missing file,
/// sandbox denial, busy database or incompatible schema returns no readings.
enum PowerlogBattery {
    static func readings(at date: Date, path: String = "/private/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL")
        -> [BatteryReading] {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        let sql = """
            SELECT timestamp, Level, IsCharging FROM PLBatteryAgent_EventBackward_BatteryUI
            WHERE timestamp > ? AND timestamp <= ? ORDER BY timestamp DESC LIMIT 1440
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_double(statement, 1, date.timeIntervalSince1970 - 86_400) == SQLITE_OK,
              sqlite3_bind_double(statement, 2, date.timeIntervalSince1970) == SQLITE_OK else { return [] }
        var readings: [BatteryReading] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard [SQLITE_FLOAT, SQLITE_INTEGER].contains(sqlite3_column_type(statement, 0)),
                      [SQLITE_FLOAT, SQLITE_INTEGER].contains(sqlite3_column_type(statement, 1)) else { continue }
                guard sqlite3_column_type(statement, 2) == SQLITE_INTEGER,
                      [0, 1].contains(sqlite3_column_int64(statement, 2)) else { continue }
                let percent = sqlite3_column_double(statement, 1)
                guard (0...100).contains(percent),
                      let level = BatteryLevel(current: Int(percent.rounded()), maximum: 100,
                                               charging: sqlite3_column_int(statement, 2) == 1) else { continue }
                let timestamp = sqlite3_column_double(statement, 0)
                readings.append(BatteryReading(date: Date(timeIntervalSince1970: timestamp), level: level))
            case SQLITE_DONE: return readings.reversed()
            default: return []
            }
        }
    }
}
#endif
