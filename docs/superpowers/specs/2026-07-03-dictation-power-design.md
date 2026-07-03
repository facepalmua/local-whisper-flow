# Dictation Power (Direction A) — Design

**Date:** 2026-07-03
**Status:** approved-by-default (user away; proceeding on established pattern, open to revision)

## Goal

Make dictation itself more powerful with deterministic, offline text transforms
applied to every transcript: fix recurring mis-hearings, expand saved snippets,
and honor spoken structural commands ("new line", "new paragraph", "bullet point").

## Scope

**In this cycle (branch `dictation-power`):**
- **A1 — Replacement map.** User-defined `from → to` fixes always applied (e.g.
  "Alamo" → "Ollama"). Whole-phrase, case-insensitive.
- **A2 — Snippets.** User-defined `trigger → expansion` (e.g. "my work email" →
  "you@example.com"). Same mechanism, different intent.
- **A3 — Spoken formatting.** "new paragraph"→blank line, "new line"→line break,
  "bullet point"/"new bullet"→"- " list item. Extensible command table.

**Deferred to a later slice (its own spec):**
- **A4 — Streaming inject-as-you-go.** Injecting partial text live while you speak
  is architecturally different (partial injection + reconciliation into arbitrary
  apps) and risky. The overlay already shows live partials (`StreamManager`), so
  the immediate value is covered. Deferred.

## Design decisions (defaults chosen while user is away — override freely)

1. **One pure engine, three uses.** `DictationTransforms.apply` runs an ordered
   pipeline: replacements → snippets → spoken formatting. Snippets and
   replacements share `applyMap` (find→replace); they differ only in Settings
   UX and intent. DRY.
2. **Runs BEFORE cleanup, on the raw transcript.** Replacements/snippets must be
   fixed before the coach + cleanup see the text; formatting produces real
   newlines. To stop the local cleanup LLM from flattening that structure,
   `cleanup` gains a `preserveStructure` flag (set when the transformed text
   contains a newline) that appends "keep all existing line breaks and list
   structure intact" to its prompt.
3. **Transformed text is the new raw.** History stores the transformed transcript
   (so you see "Ollama", not "Alamo"), and the coach analyzes it. Formatting
   markers are structural and the coach already ignores punctuation/structure.
4. **Formatting commands are multi-word only.** Only low-ambiguity phrases ("new
   line", "new paragraph", "bullet point", "new bullet") — NOT single words like
   "period"/"comma" (the cleanup LLM already punctuates, and single words collide
   with real content). Toggleable via `spokenFormatting` (default on). Documented
   tradeoff: a literal "new line" in content will convert; disable the toggle for
   that dictation.
5. **All offline + deterministic.** No LLM, no network in the transform — fully
   unit-testable and instant.

---

## A1/A2/A3 — `DictationTransforms` (pure, testable)

```swift
enum DictationTransforms {
    /// Ordered: replacements → snippets → spoken formatting.
    static func apply(_ text: String, replacements: [String: String],
                      snippets: [String: String], formatting: Bool) -> String

    /// Whole-phrase, case-insensitive find→replace. Longest keys first so
    /// multi-word triggers beat their prefixes. Empty keys skipped.
    static func applyMap(_ text: String, _ map: [String: String]) -> String

    /// Structural commands (extensible table). Collapses 3+ newlines, trims.
    static func applyFormatting(_ text: String) -> String
}
```
Command table (order matters — longer phrases first):
`"new paragraph"→"\n\n"`, `"new line"→"\n"`, `"bullet point"→"\n- "`, `"new bullet"→"\n- "`.
Matching uses `\b…\b` word boundaries + `.caseInsensitive`; replacement values are
escaped as regex templates.

## Pipeline wiring (`Orchestrator.process`)

After STT, before cleanup:
```swift
let text = DictationTransforms.apply(stt.text,
    replacements: settings.replacements, snippets: settings.snippets,
    formatting: settings.spokenFormatting)
```
Use `text` as the cleanup input, the injected text (when cleanup off), the history
`raw`, and the coach input. `cleanup(... preserveStructure: text.contains("\n"))`.

## `OllamaClient.cleanup`

Add `preserveStructure: Bool = false`; when true append to the system prompt:
"Keep all existing line breaks and list structure exactly as given; do not merge lines."

## Settings

- `@Published var replacements: [String: String]` (UserDefaults JSON, default `[:]`).
- `@Published var snippets: [String: String]` (default `[:]`).
- `@Published var spokenFormatting: Bool` (default `true`).
- Settings UI: two dictionary editors (reuse the `appStyles` row pattern) —
  "Replacements (fix mis-hearings)" and "Snippets (expand phrases)" — plus a
  "Spoken formatting commands" toggle with caption listing the supported phrases.

## Files

- **Create:** `DictationTransforms.swift`.
- **Modify:** `Settings.swift` (+3 properties), `OllamaClient.swift`
  (+`preserveStructure`), `Orchestrator.swift` (transform step + preserve flag),
  `Views/DashboardView.swift` (SettingsTab editors + toggle), `main.swift`
  (`transformtest`), `README.md`.

## Testing plan

Headless `transformtest`: replacements (case-insensitive), snippet expansion,
longest-key-first precedence, formatting (new line / new paragraph / bullet),
and a full combined `apply`. Plus the full regression suite. Manual (user):
add a replacement + snippet, dictate using "new line"/"bullet point", confirm
the inserted text has the structure and substitutions.

## Out of scope / YAGNI

Streaming inject-as-you-go (A4), per-app snippet sets, regex-authored user rules,
single-word punctuation commands, spoken capitalization ("all caps").
