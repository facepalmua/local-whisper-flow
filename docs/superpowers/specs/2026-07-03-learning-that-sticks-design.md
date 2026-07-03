# localWhisperFlow — "Learning That Sticks" (Direction B) Design

**Date:** 2026-07-03 · **Status:** Approved by Bogdan (chat, 2026-07-03)

Turns the app from *capturing* mistakes into *making the user improve* from them, via three cohesive subsystems: spaced-repetition review (B1), targeted pronunciation drills (B2), and adaptive quiz difficulty (B3). Native macOS SwiftUI, macOS 14+, existing SQLite store + Python pronunciation sidecar.

## Goals

- **B1**: schedule *what to review when* (SM-2), surface a daily "due" queue at the top of Learn + in the reminder popup.
- **B2**: proactive, curated Ukrainian→English minimal-pair drills, scored by the existing pronunciation sidecar, with per-sound progress and a "recommended for you" pick.
- **B3**: quiz difficulty that scales to a derived CEFR-ish level from recent quiz accuracy + mistakes trend.

## Non-goals

- Changing dictation, cleanup, coach, or lesson generation.
- New ML models (B2 reuses the installed wav2vec2 sidecar).
- Cloud sync / multi-device.

---

## B1 — Spaced repetition + daily due queue

### Scheduler (pure, testable)

`SM2` enum, no I/O:

```swift
enum SM2Grade { case again, good, easy }

struct SM2State { var intervalDays: Double; var ease: Double; var reps: Int; var lapses: Int }

enum SM2 {
    static let minEase = 1.3
    /// Anki-style SM-2. New card: reps 0. Returns next state.
    static func next(_ s: SM2State, grade: SM2Grade) -> SM2State
}
```

Rules:
- **again**: `reps=0`, `lapses+1`, `interval=1`, `ease=max(minEase, ease-0.20)`.
- **good**: `reps+1`; interval: reps 0 → 1, reps 1 → 6, else `round(interval*ease)`; ease unchanged.
- **easy**: `reps+1`; interval: reps 0 → 4, else `round(interval*ease*1.3)`; `ease+0.15`.
- Interval capped at 365 days.

`due_at` after review = `now + intervalDays`.

### Data (cards table migration — idempotent)

```sql
ALTER TABLE cards ADD COLUMN due_at REAL;         -- NULL = new = due now
ALTER TABLE cards ADD COLUMN interval_days REAL NOT NULL DEFAULT 0;
ALTER TABLE cards ADD COLUMN ease REAL NOT NULL DEFAULT 2.5;
ALTER TABLE cards ADD COLUMN reps INTEGER NOT NULL DEFAULT 0;
ALTER TABLE cards ADD COLUMN lapses INTEGER NOT NULL DEFAULT 0;
```

Existing `box`/`last_review` columns stay (unused by new UI; not removed to keep migration safe). `Flashcard` gains `dueAt: Date?`, `intervalDays: Double`, `ease: Double`, `reps: Int`, `lapses: Int`.

### LearnStore API

- `dueCards(now: Date = Date()) -> [Flashcard]` — `due_at IS NULL OR due_at <= now`, hidden cards (`value_score < 40`) excluded, ordered `due_at ASC NULLS FIRST`.
- `dueCount(now:) -> Int`.
- `schedule(id: Int64, grade: SM2Grade, now: Date = Date())` — loads current SM2State from the row, applies `SM2.next`, writes back `interval_days/ease/reps/lapses/due_at` and `last_review`.
- Interval label helper (view-side): `nil/0` → "new", `<1` → "due now", `<21` → "due in Nd", else "learned · Nw".

### Review UI — `DueReviewSheet`

Reuses PracticeSheet mechanics. Per card: front ("You said: …") → **Show (␣)** → back + explanation → three buttons with next-interval hints:
- **Again (1)** "· 1d" · **Good (2)** "· Nd" · **Easy (3)** "· Nd"
Each computes its hint via `SM2.next` on the card's state. On grade: `store.schedule(...)`, advance. End screen: "Reviewed N · come back in Xh" (Xh = time to next `due_at`). On dismiss: `logPractice(kind: "review")` once (keeps streak).

### Surfaces

- **Learn tab top banner** (above progress strip): if `dueCount > 0`, a filled accent pill card **"Review N due cards →"** opening `DueReviewSheet(cards: dueCards)`. If 0: calm "✓ All caught up — next review in Xh" (or "No cards yet" when none exist).
- **Reminder popup** (`ReminderScheduler`): the count shown and the panel's practice session both switch from "all cards" to **due cards**; "Practice now" launches the due review. If nothing is due, the reminder does not fire.

---

## B2 — Ukrainian→English pronunciation drills

### Content (bundled, static)

`DrillContent.swift` — a Swift array, no network/LLM:

```swift
struct DrillItem: Hashable { let target: String; let ipa: String; let tip: String }
struct DrillCategory: Identifiable, Hashable {
    let id: String          // e.g. "th_voiceless"
    let name: String        // "TH (voiceless) — think, not sink"
    let phoneme: String     // "/θ/"
    let items: [DrillItem]
}
enum DrillContent { static let categories: [DrillCategory] }  // ~7 categories × ~6 items
```

Categories: `/θ/` (think–sink), `/ð/` (this–dis), **w vs v** (west–vest), **vowel length** (ship–sheep, full–fool), `/r/` (right–light-ish), **word stress** (a few multi-syllable business words), `/ŋ/` (thing–thin). Items carry a plain-English tip ("put your tongue between your teeth for 'th'").

### Flow — `DrillSheet`

Pick a category (or the recommended one) → per item: show `target` + `ipa` + `tip` → **Record (R)** (reuse `AudioRecorder`, save temp WAV) → `PronunciationService.analyze(audioPath:, transcript: item.target, model:)` → show overall score + the weakest word/sound + Retry/Next. ≥70 = pass. Reuses the installed pyenv + wav2vec2 sidecar unchanged.

### Targeting + progress

- `drill_log` table: `(id, category, target, score, date)`.
- `LearnStore.logDrill(category:target:score:)`, `drillStats() -> [ (category, avgScore, attempts) ]`.
- **Recommended category** (deterministic): among categories that have `drill_log` attempts, pick the one with the **lowest average score** (weakest sound). If no drills have been done yet, recommend the **first category in `DrillContent.categories`** (`/θ/` — the most common Ukrainian-speaker difficulty). No history/phoneme heuristic — keep it simple and predictable.
- **Learn tab "Pronunciation" card**: recommended category button + a compact per-category score row (avg %, attempts) so improvement is visible over time. Only shown when `PronunciationService.isAvailable`.

---

## B3 — Adaptive quiz difficulty

### Data + level

- `quiz_log` table: `(id, correct, total, date)`; `LearnStore.logQuiz(correct:total:)`, `recentQuizAccuracy(lastN:5) -> Double?`.
- Pure `ProficiencyLevel.estimate(quizAccuracy: Double?, mistakesPer100w: Double?) -> String` returning `"A2" | "B1" | "B2"`:
  - Start B1. Bump to B2 if quiz accuracy ≥ 0.85 **and** mistakes/100w ≤ 3 (when known). Drop to A2 if quiz accuracy < 0.5 **or** mistakes/100w ≥ 8. Otherwise B1. Missing signals → treat as neutral (stay B1).

### Wiring

- `QuizService.generate(...)` gains `level: String = "B1"`. The prompt gains: "Write questions at CEFR level {level} for a non-native speaker; include 1–2 slightly harder 'stretch' questions." Question sourcing already biases to focus topics + past mistakes; add the level line only.
- `QuizSheet` computes level via `ProficiencyLevel.estimate(recentQuizAccuracy, ProgressStats.mistakesPer100w7d)` before calling `generate`, and on finish calls `logQuiz(correct: score, total: questions.count)`.
- Fallback-from-cards quiz unchanged.

---

## File plan

- New: `SM2.swift`, `DrillContent.swift`, `Views/DueReviewSheet.swift`, `Views/DrillSheet.swift`, `ProficiencyLevel.swift`.
- Modify: `LearnStore.swift` (migrations + due/schedule/drill_log/quiz_log/drillStats/recentQuizAccuracy), `Views/LearnView.swift` (due banner + Pronunciation card + wire quiz level/logging), `ReminderScheduler.swift` (due-cards), `QuizService.swift` (`level` param), `main.swift` (`sm2test` + extended `learntest`).

## Testing (headless)

- **`sm2test`**: again resets interval to 1 and drops ease (floored at 1.3); good grows 1→6→×ease; easy jumps and raises ease; interval caps at 365.
- **`learntest`** (extended): after `schedule(good)` a card's `due_at` is in the future and `dueCount` excludes it; a fresh card is due; `logDrill` + `drillStats` round-trip; `logQuiz` + `recentQuizAccuracy` round-trip; `ProficiencyLevel.estimate` returns A2/B1/B2 for representative inputs.
- Drill audio scoring is the same path `prontest` already verifies; `DrillContent` load asserted (≥5 categories, every item non-empty).
- Existing `selftest`/`quiztest`/`lessontest`/`claudetest` stay green.

## Error handling

- All new SQLite DDL idempotent; new columns have safe defaults so existing cards migrate to "new/due now".
- Drills degrade gracefully when the sidecar is unavailable (section hidden, matching current pronunciation behavior).
- SM-2 clamps ease ≥ 1.3 and interval ≤ 365; grading a card with no prior state uses reps 0.
