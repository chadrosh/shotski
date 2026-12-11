import Foundation
import SQLite3

/// One saved capture in the library.
struct Capture: Identifiable, Hashable {
    var id: Int64
    var path: String
    var kind: String          // png | gif | mp4
    var createdAt: Date
    var width: Int
    var height: Int
    var bytes: Int64
    var sourceApp: String
    var windowTitle: String
    var title: String
    var note: String
    var tags: String          // comma separated
    var ocrText: String
    var favorite: Bool

    var url: URL { URL(fileURLWithPath: path) }
    var fileName: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Small SQLite wrapper. One connection, guarded by a lock.
/// The library lives at ~/Library/Application Support/Shotski/library.sqlite.
final class DB {
    static let shared = DB()
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    static var supportDir: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shotski", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private init() {
        let path = DB.supportDir.appendingPathComponent("library.sqlite").path
        sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        exec("PRAGMA journal_mode=WAL;")
        migrate()
    }

    private func migrate() {
        exec("""
        CREATE TABLE IF NOT EXISTS captures(
          id INTEGER PRIMARY KEY,
          path TEXT UNIQUE NOT NULL,
          kind TEXT NOT NULL,
          created_at REAL NOT NULL,
          width INTEGER DEFAULT 0,
          height INTEGER DEFAULT 0,
          bytes INTEGER DEFAULT 0,
          source_app TEXT DEFAULT '',
          window_title TEXT DEFAULT '',
          title TEXT DEFAULT '',
          note TEXT DEFAULT '',
          tags TEXT DEFAULT '',
          ocr_text TEXT DEFAULT '',
          ocr_done INTEGER DEFAULT 0,
          favorite INTEGER DEFAULT 0,
          deleted INTEGER DEFAULT 0,
          ai_summary TEXT DEFAULT '',   -- reserved for the AI layer
          embedding BLOB                -- reserved for semantic search
        );
        CREATE INDEX IF NOT EXISTS idx_created ON captures(created_at DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS captures_fts USING fts5(
          title, note, tags, ocr_text, source_app, window_title, file_name,
          tokenize='unicode61 remove_diacritics 2');
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
        """)
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK, let err { NSLog("Shotski SQL error: \(String(cString: err))"); sqlite3_free(err) }
        return rc == SQLITE_OK
    }

    // MARK: statements

    private func prepare(_ sql: String) -> OpaquePointer? {
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &st, nil) != SQLITE_OK {
            NSLog("Shotski prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql)")
            return nil
        }
        return st
    }

    private func bind(_ st: OpaquePointer?, _ args: [Any?]) {
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(st, idx)
            case let v as String: sqlite3_bind_text(st, idx, v, -1, SQLITE_TRANSIENT)
            case let v as Int: sqlite3_bind_int64(st, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(st, idx, v)
            case let v as Double: sqlite3_bind_double(st, idx, v)
            case let v as Bool: sqlite3_bind_int(st, idx, v ? 1 : 0)
            default: sqlite3_bind_null(st, idx)
            }
        }
    }

    private func str(_ st: OpaquePointer?, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(st, i) else { return "" }
        return String(cString: c)
    }

    @discardableResult
    func run(_ sql: String, _ args: [Any?] = []) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql) else { return false }
        defer { sqlite3_finalize(st) }
        bind(st, args)
        let rc = sqlite3_step(st)
        return rc == SQLITE_DONE || rc == SQLITE_ROW
    }

    func scalar(_ sql: String, _ args: [Any?] = []) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql) else { return 0 }
        defer { sqlite3_finalize(st) }
        bind(st, args)
        return sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_int64(st, 0) : 0
    }

    // MARK: captures

    private let cols = "id,path,kind,created_at,width,height,bytes,source_app,window_title,title,note,tags,ocr_text,favorite"

    private func row(_ st: OpaquePointer?) -> Capture {
        Capture(id: sqlite3_column_int64(st, 0), path: str(st, 1), kind: str(st, 2),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(st, 3)),
                width: Int(sqlite3_column_int64(st, 4)), height: Int(sqlite3_column_int64(st, 5)),
                bytes: sqlite3_column_int64(st, 6), sourceApp: str(st, 7), windowTitle: str(st, 8),
                title: str(st, 9), note: str(st, 10), tags: str(st, 11), ocrText: str(st, 12),
                favorite: sqlite3_column_int(st, 13) != 0)
    }

    func hasPath(_ path: String) -> Bool {
        scalar("SELECT COUNT(*) FROM captures WHERE path=?", [path]) > 0
    }

    /// Insert a capture (or return the existing id for that path).
    @discardableResult
    func insert(path: String, kind: String, createdAt: Date, width: Int, height: Int, bytes: Int64,
                sourceApp: String = "", windowTitle: String = "") -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let existing = scalar("SELECT id FROM captures WHERE path=?", [path])
        if existing > 0 { return existing }
        run("""
            INSERT INTO captures(path,kind,created_at,width,height,bytes,source_app,window_title)
            VALUES(?,?,?,?,?,?,?,?)
            """, [path, kind, createdAt.timeIntervalSince1970, width, height, bytes, sourceApp, windowTitle])
        let id = sqlite3_last_insert_rowid(db)
        reindex(id)
        return id
    }

    func get(_ id: Int64) -> Capture? {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare("SELECT \(cols) FROM captures WHERE id=?") else { return nil }
        defer { sqlite3_finalize(st) }
        bind(st, [id])
        return sqlite3_step(st) == SQLITE_ROW ? row(st) : nil
    }

    /// Keeps the full-text index in step with a row: delete by rowid, then insert.
    func reindex(_ id: Int64) {
        lock.lock(); defer { lock.unlock() }
        run("DELETE FROM captures_fts WHERE rowid=?", [id])
        guard let c = get(id) else { return }
        run("""
            INSERT INTO captures_fts(rowid,title,note,tags,ocr_text,source_app,window_title,file_name)
            VALUES(?,?,?,?,?,?,?,?)
            """, [id, c.title, c.note, c.tags, c.ocrText, c.sourceApp, c.windowTitle, c.fileName])
    }

    func update(_ id: Int64, title: String? = nil, note: String? = nil, tags: String? = nil,
                ocrText: String? = nil, favorite: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let title { run("UPDATE captures SET title=? WHERE id=?", [title, id]) }
        if let note { run("UPDATE captures SET note=? WHERE id=?", [note, id]) }
        if let tags { run("UPDATE captures SET tags=? WHERE id=?", [tags, id]) }
        if let ocrText { run("UPDATE captures SET ocr_text=?, ocr_done=1 WHERE id=?", [ocrText, id]) }
        if let favorite { run("UPDATE captures SET favorite=? WHERE id=?", [favorite, id]) }
        reindex(id)
    }

    func markOCRDone(_ id: Int64) { run("UPDATE captures SET ocr_done=1 WHERE id=?", [id]) }

    func markDeleted(_ id: Int64) {
        run("UPDATE captures SET deleted=1 WHERE id=?", [id])
        run("DELETE FROM captures_fts WHERE rowid=?", [id])
    }

    func pendingOCR(limit: Int) -> [Capture] {
        query("SELECT \(cols) FROM captures WHERE ocr_done=0 AND deleted=0 AND kind='png' ORDER BY created_at DESC LIMIT ?", [limit])
    }

    enum Filter: String, CaseIterable { case all = "All", screenshots = "Screenshots", videos = "Videos", gifs = "GIFs", favorites = "Favorites" }

    /// Search the library. Empty text lists newest first.
    func search(_ text: String, filter: Filter = .all, limit: Int = 20000) -> [Capture] {
        var whereParts = ["c.deleted=0"]
        switch filter {
        case .all: break
        case .screenshots: whereParts.append("c.kind='png'")
        case .videos: whereParts.append("c.kind='mp4'")
        case .gifs: whereParts.append("c.kind='gif'")
        case .favorites: whereParts.append("c.favorite=1")
        }
        let q = DB.ftsQuery(text)
        let colsC = cols.split(separator: ",").map { "c.\($0)" }.joined(separator: ",")
        if q.isEmpty {
            return query("SELECT \(colsC) FROM captures c WHERE \(whereParts.joined(separator: " AND ")) ORDER BY c.created_at DESC LIMIT ?", [limit])
        }
        return query("""
            SELECT \(colsC) FROM captures_fts f JOIN captures c ON c.id=f.rowid
            WHERE captures_fts MATCH ? AND \(whereParts.joined(separator: " AND "))
            ORDER BY c.created_at DESC LIMIT ?
            """, [q, limit])
    }

    /// Turns free text into a safe FTS5 prefix query: `hub deal` → `"hub"* "deal"*`.
    static func ftsQuery(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace })
            .map { $0.replacingOccurrences(of: "\"", with: "") }
            .filter { !$0.isEmpty }
            .map { "\"\($0)\"*" }
            .joined(separator: " ")
    }

    func count() -> Int64 { scalar("SELECT COUNT(*) FROM captures WHERE deleted=0") }

    private func query(_ sql: String, _ args: [Any?]) -> [Capture] {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql) else { return [] }
        defer { sqlite3_finalize(st) }
        bind(st, args)
        var out: [Capture] = []
        while sqlite3_step(st) == SQLITE_ROW { out.append(row(st)) }
        return out
    }
}
