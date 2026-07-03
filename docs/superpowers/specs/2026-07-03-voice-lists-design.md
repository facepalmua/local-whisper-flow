# localWhisperFlow — Voice Lists (Direction E) Design

**Date:** 2026-07-03 · **Status:** Approved by Bogdan (chat, 2026-07-03 — "all of it")

Turn dictated, list-like speech into clean lists — both **inline** (formatted at the cursor, anywhere) and **saved** (a named, checkable Lists tab in the app). Example: *"I want to grab three things at the grocery store: milk for the cakes, eggs for breakfast, white bread."*

## Goals

- **Phase 1 — Smart list formatting:** when the user dictates an enumeration, the cleanup output is a Markdown list (item + optional note), inserted at the cursor. Toggle in Settings (default on). Zero extra latency — folded into the existing cleanup call.
- **Phase 2 — Saved Lists:** a "Lists" sidebar tab with named, checkable lists (SQLite). Add items by voice (record → transcribe → parse → append), by typing, check off, reorder, delete. A "Save as list" button on any History entry turns a past dictation into a list.

## Non-goals

- Global command-mode routing ("add milk to my grocery list" from anywhere) — deferred (fragile intent routing; YAGNI for v1). Add-by-voice is scoped to the Lists tab.
- Sync, sharing, reminders/due-dates on list items.
- Changing dictation capture, coach, lessons, or spaced repetition.

---

## Phase 1 — Smart list formatting (cleanup layer)

**Where:** `OllamaClient.cleanup(...)` and the Claude/Ollama cleanup path (`EngineRouter` is only for learning; dictation cleanup stays on local Ollama — unchanged). Add a `smartLists: Bool` parameter (from `Settings.smartLists`, default `true`) that appends this to the cleanup system prompt when true:

> "If the speaker is clearly enumerating multiple distinct items (a list of things, steps, or things to buy/do), format the result as a Markdown list: an optional short lead-in line ending with a colon, then one `- item` per line. If the speaker gave a reason or detail for an item, append it as ` — note`. Otherwise return normal prose. Do not invent items."

**Result:** the cleaned text (already inserted at the cursor by `TextInjector`) becomes a bullet list when appropriate. No structured extraction, no storage touch on the hot path — pure formatting. `Orchestrator.process` passes `smartLists: Settings.shared.smartLists`.

**Setting:** a Toggle "Smart lists (format dictated lists as bullets)" in the cleanup section of Settings.

---

## Phase 2 — Saved Lists

### Data — new `ListStore` (own SQLite file `lists.sqlite` in App Support)

```sql
CREATE TABLE lists (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL, created REAL NOT NULL
);
CREATE TABLE list_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    list_id INTEGER NOT NULL, text TEXT NOT NULL, note TEXT,
    done INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL DEFAULT 0,
    created REAL NOT NULL
);
```

Separate DB from `history.sqlite` (clean boundary; lists aren't coupled to dictation history). Uses the same SQLite3 C-API patterns as `HistoryStore`/`LearnStore` (serial queue, `SQLITE_TRANSIENT`).

`TodoList { id, name, created, itemCount, doneCount }`, `ListItem { id, listID, text, note, done, position }`.

API: `createList(name) -> Int64`, `renameList(id, name)`, `deleteList(id)`, `lists() -> [TodoList]`, `items(listID) -> [ListItem]` (ordered by position), `addItem(listID, text, note)`, `addItems(listID, [(text, note)])`, `toggleItem(id)`, `deleteItem(id)`, `reorder(listID, orderedIDs)`.

### `ListParser` — free text → structured list

`struct ParsedList: Codable { let name: String?; let items: [ParsedItem] }`, `ParsedItem { text, note? }`.
`func parse(_ text: String, engine: LearningEngine? = nil) async -> ParsedList` — asks the engine (via `EngineRouter.current()`, so Opus when selected) for strict JSON:
`{"name":"Grocery","items":[{"text":"Milk","note":"for the cakes"},{"text":"Eggs","note":"for breakfast"},{"text":"White bread"}]}` — parsed with `LLMJSON`.
**Deterministic fallback** (engine down / unparseable): drop any lead-in before the first colon; split remaining on newlines, `•/-`, commas, and " and "; per item, split a trailing ` — note` / `(note)` / ` for …` into `note`. Always returns something usable. Suggested `name`: from the "<X> list" phrase if present, else "List".

### Lists tab UI (new sidebar item)

- **Sidebar:** insert "Lists" (`list.bullet` icon) between Learn and Settings. `dashboardTab` becomes History 0 / Learn 1 / Lists 2 / Settings 3; `.commands` becomes ⌘1–⌘4; navigationTitle array updated.
- **List index:** cards for each list (name, "N items · M done", a thin progress bar). "＋ New list" (names via a small prompt). Tap → detail.
- **List detail:** checkable rows (checkbox toggles `done`, done items dim + strikethrough), item text + muted note. Add row: a text field (⏎ to add) and an **"Add by voice"** button. Delete item (trailing trash), delete/rename list. Reorder via up/down or drag (up/down buttons for v1 — simplest, no drag deps).
- **Add by voice:** button → `AudioRecorder` records → `WhisperClient` transcribes → `ListParser.parse` → `addItems(...)`. A small "Recording… / Adding…" state. Reuses whisper-server; no new infra.
- Styling matches the light card theme (white cards, accent, capsule buttons).

### History → Lists bridge

On `EntryDetailView`, add a **"Save as list"** button. It runs `ListParser.parse(entry.cleanedText ?? entry.rawText)`, creates a list named `parsed.name ?? "List"`, adds the items, and confirms "✓ Saved N items to '<name>' — Open Lists" (switches `dashboardTab` to Lists). Turns any past dictation into a list without touching the hot path.

---

## File plan

- New: `ListStore.swift`, `ListParser.swift`, `Views/ListsView.swift` (index + detail + add-by-voice).
- Modify: `Settings.swift` (`smartLists`), `OllamaClient.swift` (cleanup `smartLists` param + prompt), `Orchestrator.swift` (pass `smartLists`; hold a `ListStore`), `Views/DashboardView.swift` (sidebar item + Lists case + EntryDetailView "Save as list"), `main.swift` (⌘ commands already; add `liststest`).

## Testing (headless)

- **`liststest`**: `ListStore` on a temp DB — create list, add items, `items()` ordered by position, `toggleItem` flips done, `reorder` reorders, `deleteItem`/`deleteList` remove; `ListParser` **fallback** parses `"grocery list: milk for the cakes, eggs for breakfast, white bread"` into 3 items with the first two carrying notes and name "Grocery" (no engine call — deterministic path asserted).
- Existing `sm2test`/`learntest`/`quiztest`/`lessontest ollama`/`selftest` stay green.
- Smart-list formatting (Phase 1) is an LLM prompt change verified by dictating a list in the running app (manual) — the cleanup call itself is already covered by `selftest`.

## Error handling

- New SQLite DDL idempotent; `ListStore` init failure is non-fatal (Lists tab shows an error/empty state).
- `ListParser` always returns a usable result via the deterministic fallback when the engine is unavailable or returns unparseable JSON.
- Add-by-voice degrades: if transcription is empty, no items added; if parse yields nothing, show "Didn't catch any items."
- `smartLists` off → cleanup behaves exactly as today.
