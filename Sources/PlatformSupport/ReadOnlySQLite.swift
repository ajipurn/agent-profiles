import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(SQLite3)
import SQLite3
#endif

/// A SQLite database opened for reading, wherever the platform has SQLite:
/// the system library on macOS, and on Windows `winsqlite3.dll`, which ships
/// with Windows 10 and later. That one is loaded at run time from System32, so
/// the engine needs no SQLite of its own. Elsewhere `open` answers nil.
///
/// Only what reading rows needs: open, run a query without parameters, step
/// through its rows, close.
public final class ReadOnlySQLite {
    private let db: OpaquePointer

    /// True when this platform can open SQLite databases at all.
    public static var isAvailable: Bool { API.shared != nil }

    /// Opens `path`; nil when it can't be opened as SQLite. Nothing here
    /// writes rows, but `privateCopy` opens read-write all the same: SQLite
    /// may then replay a `-wal` file copied next to it, which a read-only
    /// connection can't always do. Use it only on a copy this process owns.
    public init?(path: String, privateCopy: Bool = false) {
        guard let api = API.shared else { return nil }
        let flags = privateCopy ? API.openReadWrite : API.openReadOnly
        var handle: OpaquePointer?
        let code = path.withCString { api.open($0, &handle, flags, nil) }
        guard code == API.ok, let handle else {
            if let handle { _ = api.close(handle) }
            return nil
        }
        _ = api.busyTimeout(handle, 250)
        db = handle
    }

    deinit {
        _ = API.shared?.close(db)
    }

    /// One row of a query, valid only inside the `rows` callback.
    public struct Row {
        fileprivate let statement: OpaquePointer
        fileprivate let api: API

        public func int64(_ column: Int) -> Int64 { api.columnInt64(statement, Int32(column)) }

        public func text(_ column: Int) -> String? {
            guard let bytes = api.columnText(statement, Int32(column)) else { return nil }
            return String(cString: bytes)
        }

        public func blob(_ column: Int) -> Data {
            let count = Int(api.columnBytes(statement, Int32(column)))
            guard count > 0, let bytes = api.columnBlob(statement, Int32(column)) else { return Data() }
            return Data(bytes: bytes, count: count)
        }
    }

    /// Runs `sql` and calls `body` for each row; `body` returns false to stop.
    /// False when the query couldn't be prepared or failed part way.
    @discardableResult
    public func rows(_ sql: String, _ body: (Row) -> Bool) -> Bool {
        guard let api = API.shared else { return false }
        var statement: OpaquePointer?
        guard sql.withCString({ api.prepare(db, $0, -1, &statement, nil) }) == API.ok, let statement else {
            return false
        }
        defer { _ = api.finalize(statement) }
        while true {
            switch api.step(statement) {
            case API.row:
                if !body(Row(statement: statement, api: api)) { return true }
            case API.done:
                return true
            default:
                return false
            }
        }
    }
}

/// The few SQLite entry points used above, as C function pointers: bound at
/// compile time where the SDK has SQLite, looked up in winsqlite3.dll on Windows.
private struct API: @unchecked Sendable {
    typealias Open = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?, Int32,
                                     UnsafePointer<CChar>?) -> Int32
    typealias Close = @convention(c) (OpaquePointer?) -> Int32
    typealias BusyTimeout = @convention(c) (OpaquePointer?, Int32) -> Int32
    typealias Prepare = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, Int32,
                                        UnsafeMutablePointer<OpaquePointer?>?,
                                        UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32
    typealias Step = @convention(c) (OpaquePointer?) -> Int32
    typealias ColumnInt64 = @convention(c) (OpaquePointer?, Int32) -> Int64
    typealias ColumnText = @convention(c) (OpaquePointer?, Int32) -> UnsafePointer<UInt8>?
    typealias ColumnBlob = @convention(c) (OpaquePointer?, Int32) -> UnsafeRawPointer?
    typealias ColumnBytes = @convention(c) (OpaquePointer?, Int32) -> Int32

    // Values from sqlite3.h; stable since SQLite 3.0.
    static let ok: Int32 = 0
    static let row: Int32 = 100
    static let done: Int32 = 101
    static let openReadOnly: Int32 = 0x0000_0001
    static let openReadWrite: Int32 = 0x0000_0002

    let open: Open
    let close: Close
    let busyTimeout: BusyTimeout
    let prepare: Prepare
    let step: Step
    let finalize: Close
    let columnInt64: ColumnInt64
    let columnText: ColumnText
    let columnBlob: ColumnBlob
    let columnBytes: ColumnBytes

    static let shared: API? = load()

    #if os(Windows)
    private static func load() -> API? {
        let loadFromSystem32: DWORD = 0x0000_0800 // LOAD_LIBRARY_SEARCH_SYSTEM32: never a planted copy
        guard let module = "winsqlite3.dll".withCString(encodedAs: UTF16.self, {
            LoadLibraryExW($0, nil, loadFromSystem32)
        }) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let address = GetProcAddress(module, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        guard let open = symbol("sqlite3_open_v2", as: Open.self),
              let close = symbol("sqlite3_close", as: Close.self),
              let busyTimeout = symbol("sqlite3_busy_timeout", as: BusyTimeout.self),
              let prepare = symbol("sqlite3_prepare_v2", as: Prepare.self),
              let step = symbol("sqlite3_step", as: Step.self),
              let finalize = symbol("sqlite3_finalize", as: Close.self),
              let columnInt64 = symbol("sqlite3_column_int64", as: ColumnInt64.self),
              let columnText = symbol("sqlite3_column_text", as: ColumnText.self),
              let columnBlob = symbol("sqlite3_column_blob", as: ColumnBlob.self),
              let columnBytes = symbol("sqlite3_column_bytes", as: ColumnBytes.self)
        else { return nil }
        return API(open: open, close: close, busyTimeout: busyTimeout, prepare: prepare, step: step,
                   finalize: finalize, columnInt64: columnInt64, columnText: columnText,
                   columnBlob: columnBlob, columnBytes: columnBytes)
    }
    #elseif canImport(SQLite3)
    private static func load() -> API? {
        API(open: { sqlite3_open_v2($0, $1, $2, $3) },
            close: { sqlite3_close($0) },
            busyTimeout: { sqlite3_busy_timeout($0, $1) },
            prepare: { sqlite3_prepare_v2($0, $1, $2, $3, $4) },
            step: { sqlite3_step($0) },
            finalize: { sqlite3_finalize($0) },
            columnInt64: { sqlite3_column_int64($0, $1) },
            columnText: { sqlite3_column_text($0, $1) },
            columnBlob: { sqlite3_column_blob($0, $1) },
            columnBytes: { sqlite3_column_bytes($0, $1) })
    }
    #else
    private static func load() -> API? { nil }
    #endif
}
