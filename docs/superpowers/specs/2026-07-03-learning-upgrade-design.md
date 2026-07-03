# localWhisperFlow v5 — Learning Upgrade Design

**Date:** 2026-07-03 · **Status:** Approved by Bogdan (chat, 2026-07-03)

## Goals

1. **UI/UX**: larger type app-wide; every practice/quiz action operable from the keyboard.
2. **AI-curated lessons**: stop showing a flat pile of mistake cards. An AI curator scores each card's learning value, hides low-value cards, and builds **themed mini-lessons** (rule explanation + best cards + exercises) from the survivors.
3. **Claude Opus 4.8 engine via Max subscription**: learning intelligence (lessons, quiz, optional coach) can run on Opus 4.8 through the user's existing Claude Code login — **not** an API key. Local Ollama remains the always-available fallback.
4. **Progress strip**: lightweight motivation stats computed from data we already store.

## Non-goals (backlog, in priority order)

- Monthly AI "English report" (LLM narrative over history)
- True spaced repetition (due dates, review forecast)
- Dictation power features (snippets, tone presets, dashboard dictation)
- Phoneme-focused pronunciation drills
- Streaming injected text (display-only partials already shipped in v3)

## 1. Engine abstraction

New protocol so learning features are engine-agnostic:

```swift
protocol LearningEngine {
    var name: String { get }
    /// One-shot text-in/text-out with a system+user prompt; returns raw text.
    func complete(system: String, user: String) async throws -> String
}
```

Implementations:

- **`OllamaEngine`** — wraps existing `OllamaClient.chat` (model from Settings.ollamaModel).
- **`ClaudeCodeEngine`** — spawns the user's Claude Code CLI headlessly:
  - Binary discovery: `~/.local/bin/claude`, then `/opt/homebrew/bin/claude`, then `which claude` via `/bin/zsh -lc`.
  - Invocation: `claude -p <prompt> --output-format json --model opus`
    (system+user prompts concatenated into one prompt with clear delimiters; `claude -p` takes a single prompt).
  - Parse the JSON envelope; `result` field is the text. `is_error == true` → throw.
  - **Auth = the user's Claude Code Max subscription.** No API key is read, stored, or sent by the app. If the CLI is missing or logged out, throw a descriptive error → caller falls back to Ollama.
  - Timeout 180s; run off the main thread.
- **Routing**: `Settings.learningEngine` = `"claude"` | `"ollama"` (default `"ollama"` until the user connects). `EngineRouter.current()` returns ClaudeCodeEngine when selected AND available, else OllamaEngine. Every fallback is surfaced in the UI as a small note ("built with local model — Claude unavailable"), never silent.

Verified on this machine: `claude` v2.1.199 at `~/.local/bin/claude`; headless probe returned `{"result":"OK"}` in 2.0s through the subscription.

**Scope of engine choice:** lessons, quiz generation, and coach analysis (per-entry + auto after dictation) use `EngineRouter`. **Dictation cleanup stays on local Ollama unconditionally** (latency + privacy of the hot path). Pronunciation stays on the local Python sidecar.

## 2. Data model (SQLite, same DB file)

```sql
-- cards: add curation columns (migrations via ALTER TABLE, errors ignored)
ALTER TABLE cards ADD COLUMN value_score INTEGER;   -- 0-100, NULL = unscored
ALTER TABLE cards ADD COLUMN score_reason TEXT;
ALTER TABLE cards ADD COLUMN topic_tag TEXT;        -- curator-assigned rule topic

CREATE TABLE IF NOT EXISTS lessons (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created REAL NOT NULL,
    title TEXT NOT NULL,
    explanation TEXT NOT NULL,        -- plain-English rule explanation
    exercises_json TEXT NOT NULL,     -- [{question, options[4], answer_index, explanation}]
    engine TEXT NOT NULL DEFAULT 'ollama',  -- which engine authored it
    completed_at REAL                 -- NULL = not completed
);
CREATE TABLE IF NOT EXISTS lesson_cards (
    lesson_id INTEGER NOT NULL,
    card_id INTEGER NOT NULL,
    position INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (lesson_id, card_id)
);
CREATE TABLE IF NOT EXISTS practice_log (   -- feeds streak stat
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    date REAL NOT NULL,
    kind TEXT NOT NULL                -- 'cards' | 'speaking' | 'quiz' | 'lesson'
);
```

Hidden cards = `value_score IS NOT NULL AND value_score < 40`. Hidden, **never deleted**; shown in a collapsed "Low-value (hidden by AI)" section with per-card reason and a "restore" affordance (sets value_score = NULL).

## 3. Lesson generation

### 3a. Claude engine path (preferred) — one-shot mega-prompt

Context assembled by `LessonContextBuilder`:
- All visible cards (front/back/explanation/topic) + vocab occurrence counts
- Focus topics (Settings), quiz-miss cards
- Up to 15 recent raw transcripts (truncated to ~200 chars each) so Opus sees real speech patterns

Prompt asks Opus to (1) score every card 0–100 against the four criteria — repetition (counts provided), real-mistake-vs-STT-artifact, business-communication value, rule generality; (2) assign a `topic_tag`; (3) build 2–5 themed mini-lessons, each: `title`, 3–6 sentence `explanation` in simple English, `card_ids` (4–6 best), `exercises` (2–3, same shape as quiz questions). Output: strict JSON `{card_scores:[{id,score,reason,topic}], lessons:[...]}`.

Parsing: same tolerant brace-extraction + trailing-comma repair used by quiz/coach. Partial salvage: valid card_scores applied even if lessons fail, and vice versa.

### 3b. Ollama fallback path — two-stage (from approved v5 design)

Stage 1 curator scores cards in batches of ~15 per call (gemma2-sized context, tolerant parse, 2 attempts per batch; unscored batches stay visible). Stage 2 builds one lesson per topic with ≥3 surviving cards (title/explanation/exercises per call). Same DB writes as 3a.

### 3c. Triggering

- Learn tab button **"Build my lessons"** (shows engine being used + progress).
- Auto-refresh prompt: when ≥10 new unscored cards accumulate, Learn tab shows a nudge banner (no silent background LLM runs).

## 4. Lesson UI (Learn tab rework)

- **Progress strip** (top): 4 stat tiles — words dictated (7d), mistakes/100 words (7d, with ▲▼ vs prior 7d), day streak (practice_log), lessons completed. Plus 14-day mini bar chart of mistakes/100w (pure SwiftUI; dataviz skill consulted at implementation).
- **Lessons section**: chips/cards per lesson — title, N cards, ✓ completed state. Lesson detail sheet: explanation → flip through its cards (reuses PracticeSheet mechanics) → exercises (reuses QuizSheet mechanics) → "Mark complete" (sets completed_at, logs practice, feeds strip).
- **Cards section**: visible cards only, with score badge; collapsed hidden-cards section below.
- Vocabulary + quiz sections unchanged in function; quiz generation routed via EngineRouter.

## 5. UI/UX upgrade

- **Type scale**: `Settings.uiScale` ∈ Comfortable(1.0) / Large(1.15, default) / XL(1.3). Implementation: `.environment(\.font, .system(size: 14 * scale))` at DashboardView/sheet roots + scaled named fonts for headers/cards (helper `Theme.font(_:)`). Overlay pill and menu unaffected (system-appropriate already).
- **Keyboard map** (each button shows its hint, e.g. "Got it ⏎"):
  - Quiz: options **1–4**, next **⏎**
  - Practice: reveal **Space**, Got it **⏎**, Again **A**
  - Speaking: record/stop **R**, next **⏎**, try again **A**
  - Lesson sheet: continue **⏎**
  - Tabs: **⌘1/2/3** (History/Learn/Settings); sheets close **Esc** (system)
- Settings additions: Lesson engine section (picker + **Connect & test** button showing "✓ Connected — Claude Code <version>" or login guidance), UI scale picker.

## 6. Error handling

- ClaudeCodeEngine failures (binary missing, logged out, timeout, `is_error`, unparseable) → typed error; LessonService catches → retries once → falls back to Ollama path → UI notes the fallback.
- All LLM JSON parsed tolerantly; every drop/salvage logged to `App Support/logs/lessons.log`.
- DB migrations idempotent (ALTER TABLE wrapped, errors ignored).

## 7. Testing (headless, no GUI)

- `LocalWhisperFlow claudetest` — probes ClaudeCodeEngine end-to-end (spawn, JSON parse, subscription auth), prints version + round-trip time.
- `LocalWhisperFlow lessontest [--engine claude|ollama]` — seeds a temp DB with known cards/vocab, runs full curation+lesson build, asserts: scores persisted, <40 hidden, ≥1 lesson with 4-option exercises, lesson_cards links valid. Run for BOTH engines.
- Existing `selftest` / `quiztest` / `learntest` must stay green.
- Manual: keyboard-only practice session; UI scale switch; Connect button states (connected / logged-out simulated via PATH-less env).

## 8. Privacy & cost notes (user-facing copy in Settings)

- Claude engine sends mistake data + transcript snippets to Anthropic for analysis; dictation itself never leaves the Mac. Local engine keeps everything offline.
- Claude engine consumes Claude Max plan usage (shared with Claude Code sessions); a lesson build is a single call.
