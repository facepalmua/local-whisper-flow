# Coach & Insight (Direction C) — Design

**Date:** 2026-07-03
**Status:** approved-by-default (user away; proceeding on established pattern, open to revision)

## Goal

Turn the app from a passive "correct-and-log" coach into an *active* one: (C1)
surface the single most useful correction the moment you finish dictating, and
(C2) let you practice real English conversation with Claude Opus (via the Max
subscription) that replies naturally and gently corrects you.

## Scope

**In this cycle (branch `coach-insight`):**
- **C1 — Real-time coach nudge.** After dictation is inserted and the background
  coach pass finishes, flash the top correction in the floating overlay.
- **C2 — Conversation practice.** A voice/text chat with the learning engine
  (Opus preferred) that keeps a dialogue going and corrects gently.

**Deferred to a later slice (its own spec):**
- **C3 — Monthly CEFR report.** Aggregate history + quiz/drill logs + mistake
  trends into an Opus-authored per-skill CEFR report. Deferred because with ~1
  day of accumulated data it would have nothing meaningful to summarize. It will
  build on `ProficiencyLevel`, `ProgressStats`, and the `*_log` tables already
  present.

## Design decisions (defaults chosen while user is away — override freely)

1. **Nudge default ON, throttled.** The app is explicitly a learning tool, so
   nudges are on by default, but throttled to **once per 45 s** and auto-dismiss
   after **6 s**, showing only ONE correction. A Settings toggle turns them off.
2. **Nudge is post-hoc, not mid-speech.** True mid-utterance correction isn't
   feasible (the coach needs the full transcript + an LLM pass of 1–7 s). The
   nudge appears a few seconds after your text lands. Honest name: "coach nudge."
3. **Conversation uses the single-shot engine, no protocol change.** We format
   the running dialogue into one prompt each turn (works for both Ollama and the
   Claude CLI, which are single-shot). No change to `LearningEngine`.
4. **No new DB table this slice.** Nudge persists nothing. Conversation logs a
   practice event (`logPractice("conversation")`, feeds streak/reminders) and
   funnels each correction into the existing `vocab` table via `recordVocab`, so
   conversation practice grows the same learning data as dictation. Full
   transcript persistence is YAGNI for now.
5. **Engine preference.** Conversation uses `EngineRouter.current()` — Opus when
   the lesson engine is set to Claude and the CLI is present, else local Ollama.
   The view states which one it's talking to.

---

## C1 — Real-time coach nudge

**Data flow (unchanged pipeline, one new tail step):**
```
dictate → STT → cleanup → inject → history → runCoach (background)
                                                   └─▶ NudgePicker.pick(feedback)
                                                        └─▶ (throttle ok?) OverlayController.showNudge
```

### New unit: `NudgePicker` (pure, testable)
```swift
struct Nudge: Equatable {
    enum Kind { case grammar, wordChoice }
    let quote: String
    let fixed: String     // the corrected phrasing
    let note: String      // short explanation
    let kind: Kind
    /// Compact one-liner for the overlay, e.g. "went (not go) — past tense".
    var overlayText: String
}

enum NudgePicker {
    /// Top actionable correction from a coach Feedback, or nil if none.
    /// Grammar outranks word-choice (grammar mistakes matter more day to day).
    static func pick(_ f: CoachService.Feedback) -> Nudge?
}
```
Rules: first non-empty `grammar` item → `.grammar` nudge (`fixed` = correction);
else first `word_choice` item → `.wordChoice` (`fixed` = better); else `nil`.
`overlayText` = `"\(fixed)  ✎ \(note)"` trimmed, capped ~110 chars.

### `OverlayController.showNudge(_ nudge: Nudge)`
- Sets `symbol = "pencil.and.outline"`, `tint = .indigo`, `text = nudge.overlayText`.
- Reuses the existing floating panel; auto-hides after 6 s (cancellable `hideTask`).
- `OverlayView` allows **2 lines** when `symbol == "pencil.and.outline"` (else
  the existing single-line status behavior). Guard: don't show if a recording is
  currently active (`model.symbol == "mic.fill"`).

### Orchestrator wiring
- Add `private var lastNudgeAt: Date?`.
- In `runCoach`, after `coach.analyze` returns `feedback`, and after the existing
  `updateCoach` / `recordVocab` calls:
  ```swift
  if settings.nudgeEnabled, let nudge = NudgePicker.pick(feedback),
     lastNudgeAt.map({ Date().timeIntervalSince($0) > 45 }) ?? true {
      lastNudgeAt = Date()
      overlay.showNudge(nudge)
  }
  ```
  (`overlay` is already a member of `Orchestrator`.)

### Settings
- `@Published var nudgeEnabled: Bool` (UserDefaults `nudgeEnabled`, default `true`).
- Settings UI: toggle **"Real-time coach nudges"** with caption
  "Flash the top correction in the overlay after you dictate (English only)."

### Test — `nudgetest`
- grammar+word_choice present → picks grammar; `overlayText` contains the fix.
- only word_choice → picks it as `.wordChoice`.
- both empty → `nil`.
- Pure, no servers.

---

## C2 — Conversation practice with Opus

### New unit: `ConversationService`
```swift
struct ConvTurn: Equatable { enum Role { case user, coach }; let role: Role; let text: String }
struct Correction: Codable, Equatable { let quote: String; let fixed: String; let note: String }
struct ConversationReply: Codable, Equatable { let reply: String; let correction: Correction? }

struct ConversationService {
    static let systemPrompt: String   // partner + gentle corrector, STRICT JSON
    /// Pure — folds dialogue + topic + new user line into one engine prompt.
    static func buildPrompt(history: [ConvTurn], userText: String, topic: String?) -> String
    /// Tolerant parse; nil if unusable.
    static func parse(_ raw: String) -> ConversationReply?
    /// Full round-trip; on parse failure wraps raw text as reply w/ no correction.
    func reply(history: [ConvTurn], userText: String, topic: String?,
               engine: LearningEngine) async -> ConversationReply
}
```
**System prompt** (essence): "You are a warm English conversation partner for a
non-native speaker. Keep replies to 1–3 sentences and always end with a question
to keep the conversation going. Correct at most ONE important mistake per turn
(grammar or word choice); ignore punctuation/capitalization (this is voice).
Respond with STRICT JSON: `{\"reply\":\"...\",\"correction\":{\"quote\":\"...\",
\"fixed\":\"...\",\"note\":\"...\"}}` — set `correction` to null when the user's
English was fine. JSON only."

`buildPrompt` renders:
```
Topic: <topic or "free conversation">
Conversation so far:
Coach: ...
You: ...
Coach: ...
The learner just said: "<userText>"
Reply now as Coach (JSON only).
```

### `ConversationView` (SwiftUI sheet)
- **Start:** topic chips — *Free chat*, *Small talk*, *Business meeting*, *About
  my work*, plus one seeded from `Settings.focusTopics` (e.g. "Conditionals
  practice"). Picking one seeds the first coach message.
- **Transcript:** chat bubbles — coach left (card bg), user right (accent tint).
  A correction shows as a small indigo strip under the relevant user bubble:
  "✎ *fixed* — note".
- **Input row:** `TextField` + **Send** + **mic** button. Mic records ~5 s →
  `WhisperClient.transcribe` → fills the field (user reviews, then Send). While
  the engine is thinking, show a "Coach is typing…" row and disable Send.
- **Header:** "Chatting with **Opus**" or "…**local model**" from the resolved engine.
- **End & save:** on dismiss, `learn?.logPractice(kind: "conversation")` and, for
  each correction seen, `learn?.recordVocab(word: quote, better: fixed,
  explanation: note, kind: "conversation")`.
- Styling per Theme (LWF card/primary/secondary), light scheme, `.tint(accent)`.

### Learn tab entry point
- A new `GroupBox` card near the top (below the due-review banner): title
  **"Conversation practice"**, caption "Chat with your coach — it replies and
  corrects you gently.", a `LWFPrimaryButton` **"Start conversation"** opening the
  sheet. Add `@State private var conversing = false` + `.sheet`.

### Test — `convtest`
- `buildPrompt` includes topic, prior turns, and the new user line.
- `parse` handles: clean JSON, ```-fenced JSON, `correction: null`, and returns
  nil on garbage.
- Optional live round-trip guarded by engine availability (skip cleanly if the
  Claude CLI is absent and Ollama isn't reachable) — mirrors `lessontest`.

---

## Files

- **Create:** `NudgePicker.swift`, `ConversationService.swift`,
  `Views/ConversationView.swift`.
- **Modify:** `Settings.swift` (+`nudgeEnabled`), `OverlayController.swift`
  (+`showNudge`, 2-line nudge rendering), `Orchestrator.swift` (nudge tail +
  `lastNudgeAt`), `Views/LearnView.swift` (conversation card + sheet),
  `Views/DashboardView.swift` (SettingsTab nudge toggle), `main.swift`
  (`nudgetest`, `convtest` dispatch), `README.md`.

## Testing plan

Headless: `nudgetest`, `convtest`, plus the full regression
(`liststest`, `sm2test`, `learntest`, `quiztest`, `selftest`). Manual (user):
dictate an English sentence with a mistake → see the nudge; open Learn →
Start conversation → speak a few turns → confirm replies + corrections, and that
practice/vocab updated.

## Out of scope / YAGNI

Mid-speech correction, full conversation-transcript persistence, spoken (TTS)
coach replies, multi-session conversation memory, the CEFR report (C3).
