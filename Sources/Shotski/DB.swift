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
    var modified: Double = 0  // when the file last changed, as of the last scan. 0: not noted yet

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
        if let s = Tools.sandbox {
            try? FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
            return s
        }
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shotski", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private convenience init() { self.init(path: DB.supportDir.appendingPathComponent("library.sqlite").path) }

    init(path: String) {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            NSLog("Shotski can't open its library: \(String(cString: sqlite3_errmsg(db)))")
            sqlite3_close(db); db = nil
            Toast.show("Can't open the Shotski library. New captures still save to your folder.", seconds: 6)
            return
        }
        sqlite3_busy_timeout(db, 1000)
        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA secure_delete=ON;")     // deleted text is overwritten, not just unlinked
        guard migrate() else {
            NSLog("Shotski can't update its library")
            sqlite3_close(db); db = nil
            Toast.show("Can't update the Shotski library. Is the disk full? New captures still save to your folder.", seconds: 6)
            return
        }
        scrubDeleted()
        // Trashing empties the write-ahead log, unless another program was reading the library just then. Finish that here.
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    /// Versions before this one kept the text, notes and title of captures you had moved to the Trash. Clear those once.
    private func scrubDeleted() {
        exec("INSERT INTO captures_fts(captures_fts, rank) VALUES('secure-delete', 1);")
        guard scalar("SELECT COUNT(*) FROM meta WHERE key='scrubbed'") == 0 else { return }
        for id in ids("SELECT id FROM captures WHERE deleted=1 AND path NOT LIKE 'deleted:%'") where !markDeleted(id) { return }
        if exec("INSERT INTO captures_fts(captures_fts) VALUES('optimize');") { run("INSERT OR REPLACE INTO meta VALUES('scrubbed','1')") }
    }

    private func migrate() -> Bool {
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
        return scalar("SELECT COUNT(*) FROM pragma_table_info('captures') WHERE name='modified'") > 0
            || exec("ALTER TABLE captures ADD COLUMN modified REAL NOT NULL DEFAULT 0")
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { return false }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK, let err { NSLog("Shotski SQL error: \(String(cString: err))"); sqlite3_free(err) }
        return rc == SQLITE_OK
    }

    // MARK: statements

    /// Runs `body` as one all-or-nothing change.
    private func transaction(_ body: () -> Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard exec("BEGIN IMMEDIATE") else { return false }
        if body(), exec("COMMIT") { return true }
        exec("ROLLBACK")
        return false
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        guard db != nil else { return nil }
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

    private func ids(_ sql: String) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql) else { return [] }
        defer { sqlite3_finalize(st) }
        var out: [Int64] = []
        while sqlite3_step(st) == SQLITE_ROW { out.append(sqlite3_column_int64(st, 0)) }
        return out
    }

    // MARK: captures

    private let cols = "id,path,kind,created_at,width,height,bytes,source_app,window_title,title,note,tags,ocr_text,favorite,modified"

    private func row(_ st: OpaquePointer?) -> Capture {
        Capture(id: sqlite3_column_int64(st, 0), path: str(st, 1), kind: str(st, 2),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(st, 3)),
                width: Int(sqlite3_column_int64(st, 4)), height: Int(sqlite3_column_int64(st, 5)),
                bytes: sqlite3_column_int64(st, 6), sourceApp: str(st, 7), windowTitle: str(st, 8),
                title: str(st, 9), note: str(st, 10), tags: str(st, 11), ocrText: str(st, 12),
                favorite: sqlite3_column_int(st, 13) != 0, modified: sqlite3_column_double(st, 14))
    }

    /// The capture already stored for a path, with the size and date its file had when it was indexed.
    func known(_ path: String) -> (id: Int64, kind: String, bytes: Int64, modified: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare("SELECT id,kind,bytes,modified FROM captures WHERE path=?") else { return nil }
        defer { sqlite3_finalize(st) }
        bind(st, [path])
        guard sqlite3_step(st) == SQLITE_ROW else { return nil }
        return (sqlite3_column_int64(st, 0), str(st, 1), sqlite3_column_int64(st, 2), sqlite3_column_double(st, 3))
    }

    /// Libraries made before file dates were kept: note them, without reading everything again.
    func noteDates(_ dates: [(id: Int64, modified: Double)]) {
        guard !dates.isEmpty else { return }
        _ = transaction { dates.allSatisfy { run("UPDATE captures SET modified=? WHERE id=?", [$0.modified, $0.id]) } }
    }

    /// The file at this path was changed outside Shotski: forget its old text and read it again.
    @discardableResult
    func fileChanged(_ id: Int64, width: Int, height: Int, bytes: Int64, modified: Double) -> Bool {
        transaction {
            run("UPDATE captures SET width=?, height=?, bytes=?, modified=?, ocr_text='', ocr_done=0 WHERE id=? AND deleted=0",
                [width, height, bytes, modified, id])
                && reindex(id)
        }
    }

    /// Insert a capture (or return the existing id for that path). Returns 0 if it couldn't be stored.
    @discardableResult
    func insert(path: String, kind: String, createdAt: Date, width: Int, height: Int, bytes: Int64,
                sourceApp: String = "", windowTitle: String = "", modified: Double = 0) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let windowTitle = Settings.storeWindowTitles ? windowTitle : ""     // you may have turned it off since the capture
        let existing = scalar("SELECT id FROM captures WHERE path=?", [path])
        if existing > 0 { return existing }
        var id: Int64 = 0
        let ok = transaction {
            guard run("""
                INSERT INTO captures(path,kind,created_at,width,height,bytes,source_app,window_title,modified)
                VALUES(?,?,?,?,?,?,?,?,?)
                """, [path, kind, createdAt.timeIntervalSince1970, width, height, bytes, sourceApp, windowTitle, modified]) else { return false }
            id = sqlite3_last_insert_rowid(db)
            return reindex(id)
        }
        return ok ? id : 0
    }

    func get(_ id: Int64) -> Capture? {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare("SELECT \(cols) FROM captures WHERE id=? AND deleted=0") else { return nil }
        defer { sqlite3_finalize(st) }
        bind(st, [id])
        return sqlite3_step(st) == SQLITE_ROW ? row(st) : nil
    }

    /// Keeps the full-text index in step with a row: delete by rowid, then insert. Call inside a transaction.
    private func reindex(_ id: Int64) -> Bool {
        guard run("DELETE FROM captures_fts WHERE rowid=?", [id]), let c = get(id) else { return false }
        return run("""
            INSERT INTO captures_fts(rowid,title,note,tags,ocr_text,source_app,window_title,file_name)
            VALUES(?,?,?,?,?,?,?,?)
            """, [id, c.title, c.note, c.tags, c.ocrText, c.sourceApp, c.windowTitle, c.fileName])
    }

    /// Changes the fields you pass. The row and its search entry change together or not at all.
    /// With `ifModified`, only if the file is still the version with that date.
    @discardableResult
    func update(_ id: Int64, title: String? = nil, note: String? = nil, tags: String? = nil,
                ocrText: String? = nil, favorite: Bool? = nil, ifModified: Double? = nil) -> Bool {
        transaction {
            run("""
                UPDATE captures SET title=coalesce(?,title), note=coalesce(?,note), tags=coalesce(?,tags),
                  ocr_text=coalesce(?,ocr_text), ocr_done=CASE WHEN ? THEN 1 ELSE ocr_done END,
                  favorite=coalesce(?,favorite)
                WHERE id=? AND deleted=0 AND modified=coalesce(?,modified)
                """, [title, note, tags, ocrText, ocrText != nil, favorite, id, ifModified])
                && sqlite3_changes(db) == 1 && reindex(id)
        }
    }

    /// ocr_done: 0 waiting, 1 read, 2 couldn't be read (tried again on the next re-scan).
    @discardableResult
    func markOCRFailed(_ id: Int64) -> Bool { run("UPDATE captures SET ocr_done=2 WHERE id=?", [id]) }
    func retryFailedOCR() { run("UPDATE captures SET ocr_done=0 WHERE ocr_done=2 AND deleted=0") }

    /// Forgets a capture: its text, notes and titles are cleared and its path is freed, so a restored file can come back.
    /// The empty row stays to keep the id reserved, so text recognition still running for it can't land on another capture.
    @discardableResult
    func markDeleted(_ id: Int64) -> Bool {
        let ok = transaction {
            run("""
                UPDATE captures SET deleted=1, path=?, kind='', created_at=0, width=0, height=0, bytes=0, modified=0, source_app='',
                  window_title='', title='', note='', tags='', ocr_text='', ocr_done=1, favorite=0, ai_summary='', embedding=NULL
                WHERE id=?
                """, ["deleted:" + UUID().uuidString, id])
                && run("DELETE FROM captures_fts WHERE rowid=?", [id])
        }
        if ok { exec("PRAGMA wal_checkpoint(TRUNCATE);") }   // the old text is in the write-ahead log too
        return ok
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
