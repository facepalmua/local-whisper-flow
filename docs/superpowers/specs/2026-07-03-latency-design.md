# Dictation Latency — Design

**Date:** 2026-07-03
**Status:** approved-by-default (user away; proceeding on established pattern, open to revision)

## Goal

Cut the time from "stop speaking" to "text pasted." Measured over 49 real
dictations: STT ~1.1s avg, **cleanup LLM ~3.6s avg (up to 9.5s)** — the LLM is
the bottleneck, and cold starts (model unloaded after idle) cause the 6–9s
spikes. Target the two cheapest, safest wins.

## Scope

**In this cycle (branch `latency`):**
- **L1 — Keep the model warm.** Send `keep_alive` on every Ollama call so the
  9B model stays resident, and fire a warm-up call once servers are ready so the
  first dictation isn't a cold load. Eliminates the 6–9s cold-start spikes.
- **L2 — Skip cleanup for short/clean speech.** A pure heuristic injects the raw
  (already transform-processed) transcript directly, skipping the 2–4s LLM, when
  the utterance is short and has no filler. Toggle in Settings (default on).

**Deferred (needs explicit user opt-in — riskier):**
- **L3 — Instant paste, refine in place.** Paste raw at ~1s, then replace with
  the cleaned text when the LLM finishes. Biggest perceived win, but replacing
  text in an arbitrary app is fragile (cursor moved / user typed). Its own slice.

**Not needed:**
- Faster-model option — already available via the existing Settings → LLM model
  picker (switch to a smaller installed model anytime).

## Design decisions (defaults chosen while user away — override freely)

1. **`keep_alive` = "30m".** Keeps the model loaded through an active work
   session and releases it after 30 min truly idle (balances latency vs holding
   ~6 GB unified memory). Set on both cleanup and warm-up calls; the background
   coach pass refreshes it too.
2. **Warm-up is fire-and-forget** and does NOT gate `serversReady` — the app
   still reports ready immediately; the model loads in the background.
3. **Skip heuristic is conservative.** Skip only when ≤ 6 words AND no filler
   token (um/uh/er/erm/ah/hmm, "you know", "i mean"). Anything longer or with
   filler still gets cleaned. Gated by `fastShortDictation` (default true).
   Transforms (replacements/snippets/formatting) still run when cleanup is skipped.

## L1 — Warm model

`OllamaClient`:
- Add `payload["keep_alive"] = "30m"` in `chat`.
- Add `func warmUp(model: String) async` → POST `/api/generate`
  `{model, prompt: " ", stream: false, keep_alive: "30m", options: {num_predict: 1}}`;
  ignore result/errors (best-effort).

`Orchestrator.boot()`: after `serversReady = true; status = .idle`, add
`Task { await ollama.warmUp(model: settings.ollamaModel) }`.

## L2 — Skip cleanup for short/clean speech

New pure unit `CleanupPolicy`:
```swift
enum CleanupPolicy {
    /// True → run the LLM cleanup; false → inject the raw transcript as-is.
    static func shouldClean(_ text: String, maxShortWords: Int = 6) -> Bool
}
```
Rules: word count > `maxShortWords` → true; contains a filler token → true;
else false.

`Orchestrator.process`: gate the existing cleanup block with
`if settings.cleanupEnabled, settings.fastShortDictation ? CleanupPolicy.shouldClean(text) : true { … }`
(when `fastShortDictation` is off, always clean as today).

## Settings

- `@Published var fastShortDictation: Bool` (UserDefaults, default `true`).
- Settings UI (cleanup section): Toggle "Skip cleanup for very short phrases
  (faster)" + caption.

## Files

- **Create:** `CleanupPolicy.swift`.
- **Modify:** `OllamaClient.swift` (keep_alive + warmUp), `Orchestrator.swift`
  (warm-up on boot + cleanup gate), `Settings.swift` (+`fastShortDictation`),
  `Views/DashboardView.swift` (toggle), `main.swift` (`cleanuptest`), `README.md`.

## Testing

Headless `cleanuptest`: short+clean → skip; short+filler → clean; long → clean.
Plus the full regression suite. Manual (user): dictate a short phrase ("sounds
good") → near-instant paste; dictate after a long pause → no cold-start lag.

## Out of scope / YAGNI

Instant-paste-refine (L3), per-app skip rules, streaming cleanup, STT tuning,
a configurable keep_alive duration.
