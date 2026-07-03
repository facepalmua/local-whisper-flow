# Voice Lists (Direction E) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Dictated lists — inline smart-list formatting at the cursor + a saved "Lists" tab (named, checkable lists, add-by-voice) — per `docs/superpowers/specs/2026-07-03-voice-lists-design.md`.

**Architecture:** Phase 1 adds a `smartLists` flag to the existing cleanup call (prompt-only, no new latency). Phase 2 adds a `ListStore` (new SQLite file), a `ListParser` (engine text→structured list with a deterministic fallback), a Lists sidebar tab, and a "Save as list" bridge on History entries.

**Tech Stack:** Swift 6 (SPM, `swiftLanguageMode(.v5)`), SwiftUI + AppKit, SQLite3 C API, existing whisper-server / Ollama / `EngineRouter`.

## Global Constraints

- Build dir: `$HOME/local-whisper-flow/app`; `swift build` must stay clean.
- New SQLite DDL idempotent (`CREATE TABLE IF NOT EXISTS`); `ListStore` init failure is non-fatal.
- Dictation cleanup stays on local Ollama (do NOT route it through `EngineRouter`); `EngineRouter` is used only by `ListParser`.
- `ListParser` must always return a usable result via its deterministic fallback when the engine is down or returns unparseable JSON.
- `smartLists` default **true**; when off, cleanup behaves exactly as today.
- Existing headless tests stay green: `sm2test`, `learntest`, `quiztest`, `lessontest ollama`, `selftest ../spike/testdata/nonnative.wav`.
- Deploy: `app/build-app.sh` (signs "LocalWhisperFlow Dev", **no** `codesign --deep`; run release build then sign separately).
- Light card theme: white cards, `Theme.accent`, `LWFPrimaryButton`/`LWFSecondaryButton`, `.groupBoxStyle(LWFCardStyle())` already applied at root.

---

### Task 1: Phase 1 — smart-list formatting in cleanup

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Settings.swift`
- Modify: `app/Sources/LocalWhisperFlow/OllamaClient.swift`
- Modify: `app/Sources/LocalWhisperFlow/Orchestrator.swift`
- Modify: `app/Sources/LocalWhisperFlow/Views/DashboardView.swift` (Settings toggle)

**Interfaces:**
- Consumes: existing `OllamaClient.cleanup(transcript:model:appName:appStyle:styleGuide:)`, `Settings.shared`.
- Produces: `Settings.smartLists: Bool`; `OllamaClient.cleanup(..., smartLists: Bool = false)`.

- [ ] **Step 1: Add the setting.** In `Settings.swift`, after the `styleGuide` published property block, add:

```swift
    /// Format dictated enumerations as Markdown bullet lists.
    @Published var smartLists: Bool {
        didSet { UserDefaults.standard.set(smartLists, forKey: "smartLists") }
    }
```

In `init()`, after the `styleGuide = …` line, add:

```swift
        smartLists = d.object(forKey: "smartLists") as? Bool ?? true
```

- [ ] **Step 2: Thread `smartLists` into cleanup.** In `OllamaClient.swift`, change the `cleanup` signature and prompt assembly. Find:

```swift
    func cleanup(transcript: String, model: String,
                 appName: String? = nil, appStyle: String? = nil,
                 styleGuide: String = "") async throws -> Result {
        var system = Self.cleanupSystemPrompt
        if !styleGuide.isEmpty {
            system += "\n\nThe user's personal style guide (always follow):\n\(styleGuide)"
        }
```

Replace with:

```swift
    func cleanup(transcript: String, model: String,
                 appName: String? = nil, appStyle: String? = nil,
                 styleGuide: String = "", smartLists: Bool = false) async throws -> Result {
        var system = Self.cleanupSystemPrompt
        if smartLists {
            system += "\n\nIf the speaker is clearly enumerating multiple distinct items (a list of things, steps, or things to buy/do), format the result as a Markdown list: an optional short lead-in line ending with a colon, then one \"- item\" per line. If they gave a reason or detail for an item, append it as \" — note\". Otherwise return normal prose. Do not invent items."
        }
        if !styleGuide.isEmpty {
            system += "\n\nThe user's personal style guide (always follow):\n\(styleGuide)"
        }
```

- [ ] **Step 3: Pass it from the dictation pipeline.** In `Orchestrator.swift`, find the cleanup call inside `process(...)`:

```swift
                let c = try await ollama.cleanup(
                    transcript: stt.text, model: settings.ollamaModel,
                    appName: targetApp, appStyle: settings.style(forApp: targetApp),
                    styleGuide: settings.styleGuide)
```

Replace with (add the trailing arg):

```swift
                let c = try await ollama.cleanup(
                    transcript: stt.text, model: settings.ollamaModel,
                    appName: targetApp, appStyle: settings.style(forApp: targetApp),
                    styleGuide: settings.styleGuide, smartLists: settings.smartLists)
```

- [ ] **Step 4: Add the Settings toggle.** In `DashboardView.swift` `SettingsTab`, find the cleanup toggles block:

```swift
                Toggle("Clean up transcripts (remove filler, fix grammar)", isOn: $settings.cleanupEnabled)
```

Add immediately after it:

```swift
                Toggle("Smart lists (format dictated lists as bullets)", isOn: $settings.smartLists)
```

- [ ] **Step 5: Build + selftest (cleanup path unchanged when relevant)**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`
Run: `.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys; print(json.load(sys.stdin).get('result'))"` → Expected: `ALL STAGES PASSED` (selftest calls `cleanup` without `smartLists` → default false → unchanged).

- [ ] **Step 6: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: smart-list formatting toggle in dictation cleanup"
```

---

### Task 2: ListStore (SQLite) + `liststest` (store half)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/ListStore.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `liststest`)

**Interfaces:**
- Consumes: `LWFError`, `Settings.appSupportDir`.
- Produces:
  - `struct TodoList: Identifiable, Hashable { let id: Int64; let name: String; let created: Date; let itemCount: Int; let doneCount: Int }`
  - `struct ListItem: Identifiable, Hashable { let id: Int64; let listID: Int64; let text: String; let note: String?; let done: Bool; let position: Int }`
  - `final class ListStore` with: `init(path: String? = nil) throws`, `@discardableResult createList(name: String) -> Int64`, `renameList(id: Int64, name: String)`, `deleteList(id: Int64)`, `lists() -> [TodoList]`, `items(listID: Int64) -> [ListItem]`, `@discardableResult addItem(listID: Int64, text: String, note: String?) -> Int64`, `addItems(listID: Int64, _ pairs: [(text: String, note: String?)])`, `toggleItem(id: Int64)`, `deleteItem(id: Int64)`, `reorder(listID: Int64, orderedIDs: [Int64])`

- [ ] **Step 1: Write the failing test** — in `main.swift`, insert before `if args.count >= 2, args[1] == "sm2test" {`:

```swift
if args.count >= 2, args[1] == "liststest" {
    do {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lwf-liststest-\(UUID().uuidString).sqlite").path
        let store = try ListStore(path: tmp)
        let lid = store.createList(name: "Grocery")
        store.addItems(listID: lid, [("Milk", "for the cakes"), ("Eggs", "for breakfast"), ("White bread", nil)])
        var items = store.items(listID: lid)
        guard items.count == 3, items[0].text == "Milk", items[0].note == "for the cakes",
              items[2].note == nil else { throw LWFError("addItems/items wrong: \(items)") }
        guard items.map(\.position) == [0, 1, 2] else { throw LWFError("positions not ordered") }
        // toggle
        store.toggleItem(id: items[0].id)
        guard store.items(listID: lid)[0].done else { throw LWFError("toggle failed") }
        // list summary counts
        let summary = store.lists().first { $0.id == lid }!
        guard summary.itemCount == 3, summary.doneCount == 1 else { throw LWFError("summary counts wrong: \(summary)") }
        // reorder (reverse)
        store.reorder(listID: lid, orderedIDs: items.reversed().map(\.id))
        items = store.items(listID: lid)
        guard items[0].text == "White bread" else { throw LWFError("reorder failed: \(items.map(\.text))") }
        // delete item + list
        store.deleteItem(id: items[0].id)
        guard store.items(listID: lid).count == 2 else { throw LWFError("deleteItem failed") }
        store.deleteList(id: lid)
        guard store.lists().isEmpty else { throw LWFError("deleteList failed") }
        try? FileManager.default.removeItem(atPath: tmp)
        print("LIST STORE ✓")
        // (Task 3 inserts the ListParser fallback assertions here.)
        print("LIST TEST PASSED")
        exit(0)
    } catch {
        print("LIST TEST FAILED: \(error.localizedDescription)")
        exit(1)
    }
}
```

This test is self-contained and builds on its own (store only) — the parser assertions are added in Task 3.

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error:` → Expected: non-zero (`ListStore`/`ListParser` undefined).

- [ ] **Step 3: Create `ListStore.swift`:**

```swift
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
```

- [ ] **Step 4: Build + run the store test**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow liststest`
Expected: `LIST STORE ✓`, `LIST TEST PASSED`.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: ListStore (SQLite lists + list_items) + liststest store half"
```

---

### Task 3: ListParser (engine + deterministic fallback)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/ListParser.swift`

**Interfaces:**
- Consumes: `LearningEngine`, `EngineRouter`, `LLMJSON`.
- Produces:
  - `struct ParsedItem: Codable, Hashable { let text: String; let note: String? }`
  - `struct ParsedList: Codable { let name: String?; let items: [ParsedItem] }`
  - `enum ListParser { static func fallbackParse(_ text: String) -> ParsedList; static func parse(_ text: String, engine: LearningEngine? = nil) async -> ParsedList }`

- [ ] **Step 1: Create `ListParser.swift`:**

```swift
import Foundation

struct ParsedItem: Codable, Hashable { let text: String; let note: String? }
struct ParsedList: Codable { let name: String?; let items: [ParsedItem] }

/// Turns free text ("grocery list: milk for the cakes, eggs …") into a
/// structured list. Prefers the LLM engine; always has a deterministic fallback.
enum ListParser {
    static let systemPrompt = """
    You extract a list from the user's text. Return STRICT JSON only:
    {"name":"Grocery","items":[{"text":"Milk","note":"for the cakes"},{"text":"White bread"}]}
    Rules: "name" is a short list name if the text implies one (e.g. "grocery list" → "Grocery"), else null.
    Each item is one concrete thing; put any reason/detail in "note" (omit note if none).
    Do not invent items. JSON only.
    """

    static func parse(_ text: String, engine: LearningEngine? = nil) async -> ParsedList {
        let eng = engine ?? EngineRouter.current()
        if let raw = try? await eng.complete(system: systemPrompt, user: text),
           let parsed: ParsedList = LLMJSON.decode(raw),
           !parsed.items.isEmpty {
            return parsed
        }
        return fallbackParse(text)
    }

    /// Deterministic split — no engine. Drops a lead-in before the first colon,
    /// splits on newlines / bullets / commas / " and ", and peels a trailing note.
    static func fallbackParse(_ text: String) -> ParsedList {
        var body = text
        var name: String?
        if let colon = text.firstIndex(of: ":") {
            let lead = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(text[text.index(after: colon)...])
            // "grocery list" / "shopping list" → "Grocery" / "Shopping"
            if let r = lead.range(of: #"(\w+)\s+list"#, options: .regularExpression) {
                name = lead[r].components(separatedBy: .whitespaces).first?.capitalized
            }
        }
        // Split on newlines, bullets, semicolons, commas, and " and ".
        let rawItems = body
            .replacingOccurrences(of: #"[\n•\-;]+"#, with: ",", options: .regularExpression)
            .replacingOccurrences(of: #"\band\b"#, with: ",", options: .regularExpression)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let items: [ParsedItem] = rawItems.map { raw in
            // Peel " — note" / "(note)" / " for <reason>" into note.
            if let r = raw.range(of: #"\s+[—-]\s+"#, options: .regularExpression) {
                return ParsedItem(text: String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                                  note: String(raw[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            if let r = raw.range(of: #"\s+for\s+"#, options: .regularExpression) {
                return ParsedItem(text: String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                                  note: "for " + String(raw[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            if raw.hasSuffix(")"), let open = raw.lastIndex(of: "(") {
                let t = String(raw[..<open]).trimmingCharacters(in: .whitespaces)
                let n = String(raw[raw.index(after: open)..<raw.index(before: raw.endIndex)])
                return ParsedItem(text: t, note: n)
            }
            return ParsedItem(text: raw, note: nil)
        }
        return ParsedList(name: name, items: items)
    }
}
```

- [ ] **Step 2: Add the parser assertions to `liststest`.** In `main.swift`, in the `liststest` block, replace the line `        // (Task 3 inserts the ListParser fallback assertions here.)` with:

```swift
        let parsed = ListParser.fallbackParse("grocery list: milk for the cakes, eggs for breakfast, white bread")
        guard parsed.items.count == 3,
              parsed.items[0].text.lowercased() == "milk", parsed.items[0].note == "for the cakes",
              parsed.items[2].text.lowercased() == "white bread",
              (parsed.name ?? "").lowercased().contains("grocery") else {
            throw LWFError("ListParser fallback wrong: name=\(parsed.name ?? "nil") items=\(parsed.items)")
        }
        print("LIST PARSER FALLBACK ✓")
```

- [ ] **Step 3: Run the combined `liststest`**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow liststest`
Expected: `LIST STORE ✓`, `LIST PARSER FALLBACK ✓`, `LIST TEST PASSED`.

Note on the "for" split: the test expects `note == "for the cakes"`. The `for` branch produces `"for " + "the cakes"` = `"for the cakes"` (and `"milk for the cakes"` → text `"milk"`).

- [ ] **Step 4: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: ListParser — engine + deterministic fallback"
```

---

### Task 4: Lists tab UI (index + detail + add-by-voice)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Views/ListsView.swift`
- Modify: `app/Sources/LocalWhisperFlow/Orchestrator.swift` (own a `ListStore`)

**Interfaces:**
- Consumes: `ListStore`, `TodoList`, `ListItem`, `ListParser`, `AudioRecorder`, `WhisperClient`, `Theme`, `LWFPrimaryButton`, `LWFSecondaryButton`.
- Produces: `struct ListsView: View`; `Orchestrator.lists: ListStore?`.

- [ ] **Step 1: Give Orchestrator a ListStore.** In `Orchestrator.swift`, next to `private(set) var learn: LearnStore?`, add:

```swift
    private(set) var listStore: ListStore?
```

In `boot()`, next to `learn = try? LearnStore()`, add:

```swift
        listStore = try? ListStore()
```

- [ ] **Step 2: Create `ListsView.swift`:**

```swift
import SwiftUI

/// Lists tab: index of named lists → detail with checkable items + add-by-voice.
struct ListsView: View {
    @EnvironmentObject var orch: Orchestrator
    @State private var lists: [TodoList] = []
    @State private var selected: TodoList?
    @State private var newListName = ""

    private var store: ListStore? { orch.listStore }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My lists", systemImage: "list.bullet")
                            .font(Theme.sectionTitle)
                        Text("Say or type a list; dictate items and check them off.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            TextField("New list name (e.g. Grocery)", text: $newListName)
                                .frame(maxWidth: 240)
                            Button("Create") {
                                let name = newListName.trimmingCharacters(in: .whitespaces)
                                guard !name.isEmpty, let id = store?.createList(name: name), id > 0 else { return }
                                newListName = ""
                                reload()
                            }
                            .buttonStyle(LWFSecondaryButton())
                        }
                        if lists.isEmpty {
                            Text("No lists yet — create one above.")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        ForEach(lists) { list in
                            Button { selected = list } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Theme.accent.opacity(0.14)).frame(width: 40, height: 40)
                                        Image(systemName: "checklist").foregroundStyle(Theme.accent)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(list.name).font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.text)
                                        Text("\(list.doneCount)/\(list.itemCount) done")
                                            .font(.caption).foregroundStyle(Theme.textMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.black.opacity(0.05)))
                                .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .onAppear(perform: reload)
        .sheet(item: $selected, onDismiss: reload) { list in
            ListDetailSheet(list: list, store: store)
        }
    }

    private func reload() { lists = store?.lists() ?? [] }
}

/// One list: checkable items, add by text or by voice, delete, rename.
struct ListDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let list: TodoList
    let store: ListStore?

    @State private var items: [ListItem] = []
    @State private var newText = ""
    @State private var recorder = AudioRecorder()
    @State private var voiceState = ""  // "", "Recording…", "Adding…"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(list.name, systemImage: "checklist").font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if items.isEmpty {
                        Text("No items yet — add by typing or voice below.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            Button { store?.toggleItem(id: item.id); reload() } label: {
                                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.done ? .green : .secondary)
                            }.buttonStyle(.plain)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.text)
                                    .strikethrough(item.done).foregroundStyle(item.done ? .secondary : Theme.text)
                                if let note = item.note, !note.isEmpty {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button { store?.deleteItem(id: item.id); reload() } label: {
                                Image(systemName: "trash").font(.caption)
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            HStack {
                TextField("Add an item", text: $newText)
                Button("Add") {
                    let t = newText.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    store?.addItem(listID: list.id, text: t, note: nil); newText = ""; reload()
                }
                .buttonStyle(LWFSecondaryButton())
                Button {
                    if voiceState.isEmpty { startVoice() }
                } label: {
                    Label(voiceState.isEmpty ? "Add by voice" : voiceState,
                          systemImage: "mic.fill")
                }
                .buttonStyle(LWFPrimaryButton())
                .disabled(!voiceState.isEmpty)
            }
        }
        .padding(24).frame(width: 520, height: 460)
        .onAppear(perform: reload)
    }

    private func reload() { items = store?.items(listID: list.id) ?? [] }

    private func startVoice() {
        do { try recorder.start() } catch { return }
        voiceState = "Recording…"
        // Record a fixed 4s window, then transcribe + parse + append.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard let (wav, _) = recorder.stop() else { voiceState = ""; return }
            voiceState = "Adding…"
            Task {
                defer { try? FileManager.default.removeItem(at: wav) }
                let text = (try? await WhisperClient().transcribe(wavFile: wav))?.text ?? ""
                if !text.isEmpty {
                    let parsed = await ListParser.parse(text)
                    store?.addItems(listID: list.id, parsed.items.map { ($0.text, $0.note) })
                }
                voiceState = ""
                reload()
            }
        }
    }
}
```

- [ ] **Step 3: Build**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`

- [ ] **Step 4: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: Lists tab — index, detail, add by text/voice"
```

---

### Task 5: Wire Lists into the sidebar + History "Save as list" bridge

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Views/DashboardView.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (⌘ commands)

**Interfaces:**
- Consumes: `ListsView`, `ListParser`, `Orchestrator.listStore`, `Orchestrator.dashboardTab`.
- Produces: (UI only).

- [ ] **Step 1: Add the sidebar item + detail case.** In `DashboardView.swift`, in the sidebar `List(selection:)`, insert between the Learn and Settings labels:

```swift
                Label("Lists", systemImage: "list.bullet").tag(2)
```

and change the Settings label's tag from `.tag(2)` to `.tag(3)`.

In the `detail:` switch, change it to:

```swift
                switch orch.dashboardTab {
                case 1: LearnView()
                case 2: ListsView()
                case 3: SettingsTab()
                default: HistoryTab()
                }
```

and update the navigation title array:

```swift
            .navigationTitle(["History", "Learn", "Lists", "Settings"][min(orch.dashboardTab, 3)])
```

- [ ] **Step 2: Update ⌘ shortcuts.** In `main.swift`, replace the `CommandMenu("Go")` block:

```swift
        .commands {
            CommandMenu("Go") {
                Button("History") { Orchestrator.shared.dashboardTab = 0 }.keyboardShortcut("1")
                Button("Learn") { Orchestrator.shared.dashboardTab = 1 }.keyboardShortcut("2")
                Button("Lists") { Orchestrator.shared.dashboardTab = 2 }.keyboardShortcut("3")
                Button("Settings") { Orchestrator.shared.dashboardTab = 3 }.keyboardShortcut("4")
            }
        }
```

- [ ] **Step 3: Add "Save as list" to History detail.** In `DashboardView.swift` `EntryDetailView`, add state near the top of the struct (after `let entry: HistoryEntry`):

```swift
    @State private var savedListMessage: String?
```

In the body, in the bottom `HStack` that holds the Delete button, add a Save-as-list button before the `Spacer()`:

```swift
                HStack {
                    Button {
                        Task {
                            let parsed = await ListParser.parse(entry.cleanedText ?? entry.rawText)
                            guard !parsed.items.isEmpty, let store = orch.listStore else {
                                savedListMessage = "No list items found."; return
                            }
                            let name = parsed.name ?? "List"
                            let id = store.createList(name: name)
                            store.addItems(listID: id, parsed.items.map { ($0.text, $0.note) })
                            savedListMessage = "✓ Saved \(parsed.items.count) to “\(name)”"
                            orch.dashboardTab = 2
                        }
                    } label: {
                        Label("Save as list", systemImage: "list.bullet.rectangle")
                    }
                    if let msg = savedListMessage {
                        Text(msg).font(.caption).foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        orch.history?.delete(id: entry.id)
                        orch.refreshHistory()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
```

(Replace the existing bottom `HStack { Spacer(); Button(role: .destructive) … }`.)

- [ ] **Step 4: Build + full regression**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`
Run: `.build/debug/LocalWhisperFlow liststest | tail -1` → `LIST TEST PASSED`
Run: `.build/debug/LocalWhisperFlow learntest | tail -1` → `LEARN TEST PASSED`
Run: `.build/debug/LocalWhisperFlow sm2test` → `SM2 TEST PASSED`

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: Lists sidebar tab + History 'Save as list' bridge"
```

---

### Task 6: Verify, deploy, docs

**Files:**
- Modify: `README.md`
- Deploy: `app/build-app.sh`

- [ ] **Step 1: Full headless suite**

```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
.build/debug/LocalWhisperFlow liststest | tail -1
.build/debug/LocalWhisperFlow sm2test
.build/debug/LocalWhisperFlow learntest | tail -1
.build/debug/LocalWhisperFlow quiztest | tail -1
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys; print(json.load(sys.stdin).get('result'))"
```

Expected: `LIST TEST PASSED`, `SM2 TEST PASSED`, `LEARN TEST PASSED`, `QUIZ TEST PASSED`, `ALL STAGES PASSED`.

- [ ] **Step 2: README.** Add a "Lists" bullet under the dashboard tabs (smart-list formatting toggle + Lists tab: named checkable lists, add by voice, Save-as-list from History). Add `liststest` to the Testing list. Note the new ⌘4 = Settings shortcut.

- [ ] **Step 3: Release build + deploy** (separate steps; sign without `--deep`):

```bash
cd "$HOME/local-whisper-flow"
swift build -c release --package-path app 2>&1 | tail -1
cp app/.build/release/LocalWhisperFlow LocalWhisperFlow.app/Contents/MacOS/LocalWhisperFlow
codesign --force -s "LocalWhisperFlow Dev" LocalWhisperFlow.app
pkill -f "LocalWhisperFlow.app" 2>/dev/null; sleep 1
rm -rf /Applications/LocalWhisperFlow.app && cp -R LocalWhisperFlow.app /Applications/
open /Applications/LocalWhisperFlow.app
```

Expected: app process running.

- [ ] **Step 4: Manual smoke (user-assisted, report honestly):** dictate a list ("grab three things: milk for the cakes, eggs for breakfast, white bread") into a text field → confirm it inserts as bullets (Smart lists on); open Lists (⌘3) → create a list → add by voice → check items off; open a History entry → "Save as list" → confirm it lands in Lists.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "docs: Voice Lists — README, deploy"
```
