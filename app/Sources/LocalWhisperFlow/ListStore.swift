import Foundation
import SQLite3

struct TodoList: Identifiable, Hashable {
    let id: Int64
    let name: String
    let created: Date
    let itemCount: Int
    let doneCount: Int
}

struct ListItem: Identifiable, Hashable {
    let id: Int64
    let listID: Int64
    let text: String
    let note: String?
    let done: Bool
    let position: Int
}

/// Named, checkable lists in their own SQLite file (decoupled from history).
final class ListStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "lwf.lists")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String? = nil) throws {
        let dbPath = path ?? Settings.appSupportDir.appendingPathComponent("lists.sqlite").path
        guard sqlite3_open(dbPath, &db) == SQLITE_OK else {
            throw LWFError("Cannot open lists DB at \(dbPath)")
        }
        let ddl = """
        CREATE TABLE IF NOT EXISTS lists (
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, created REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS list_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT, list_id INTEGER NOT NULL, text TEXT NOT NULL,
            note TEXT, done INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL DEFAULT 0,
            created REAL NOT NULL);
        """
        guard sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK else {
            throw LWFError("Cannot create lists tables: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func createList(name: String) -> Int64 {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO lists (name, created) VALUES (?,?);", -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, name, -1, Self.transient)
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return -1 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func renameList(id: Int64, name: String) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE lists SET name=? WHERE id=?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, name, -1, Self.transient)
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    func deleteList(id: Int64) {
        queue.sync {
            for sql in ["DELETE FROM list_items WHERE list_id=?;", "DELETE FROM lists WHERE id=?;"] {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                sqlite3_bind_int64(stmt, 1, id)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    func lists() -> [TodoList] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT l.id, l.name, l.created,
                   (SELECT COUNT(*) FROM list_items i WHERE i.list_id=l.id),
                   (SELECT COUNT(*) FROM list_items i WHERE i.list_id=l.id AND i.done=1)
            FROM lists l ORDER BY l.created DESC;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [TodoList] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(TodoList(
                    id: sqlite3_column_int64(stmt, 0),
                    name: String(cString: sqlite3_column_text(stmt, 1)),
                    created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                    itemCount: Int(sqlite3_column_int(stmt, 3)),
                    doneCount: Int(sqlite3_column_int(stmt, 4))))
            }
            return out
        }
    }

    func items(listID: Int64) -> [ListItem] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "SELECT id, list_id, text, note, done, position FROM list_items WHERE list_id=? ORDER BY position ASC, id ASC;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, listID)
            var out: [ListItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(ListItem(
                    id: sqlite3_column_int64(stmt, 0),
                    listID: sqlite3_column_int64(stmt, 1),
                    text: String(cString: sqlite3_column_text(stmt, 2)),
                    note: sqlite3_column_text(stmt, 3).map { String(cString: $0) },
                    done: sqlite3_column_int(stmt, 4) != 0,
                    position: Int(sqlite3_column_int(stmt, 5))))
            }
            return out
        }
    }

    @discardableResult
    func addItem(listID: Int64, text: String, note: String?) -> Int64 {
        queue.sync {
            var maxStmt: OpaquePointer?
            var pos = 0
            if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(position),-1)+1 FROM list_items WHERE list_id=?;", -1, &maxStmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(maxStmt, 1, listID)
                if sqlite3_step(maxStmt) == SQLITE_ROW { pos = Int(sqlite3_column_int(maxStmt, 0)) }
            }
            sqlite3_finalize(maxStmt)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO list_items (list_id, text, note, done, position, created) VALUES (?,?,?,0,?,?);", -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, listID)
            sqlite3_bind_text(stmt, 2, text, -1, Self.transient)
            if let note { sqlite3_bind_text(stmt, 3, note, -1, Self.transient) } else { sqlite3_bind_null(stmt, 3) }
            sqlite3_bind_int(stmt, 4, Int32(pos))
            sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return -1 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func addItems(listID: Int64, _ pairs: [(text: String, note: String?)]) {
        for p in pairs { addItem(listID: listID, text: p.text, note: p.note) }
    }

    func toggleItem(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE list_items SET done = 1 - done WHERE id=?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    func deleteItem(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM list_items WHERE id=?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    func reorder(listID: Int64, orderedIDs: [Int64]) {
        queue.sync {
            for (i, id) in orderedIDs.enumerated() {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, "UPDATE list_items SET position=? WHERE id=? AND list_id=?;", -1, &stmt, nil) == SQLITE_OK else { continue }
                sqlite3_bind_int(stmt, 1, Int32(i))
                sqlite3_bind_int64(stmt, 2, id)
                sqlite3_bind_int64(stmt, 3, listID)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }
}
