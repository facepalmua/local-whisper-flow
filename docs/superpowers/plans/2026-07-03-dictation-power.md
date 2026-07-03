# Dictation Power (Direction A) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Deterministic offline transforms on every transcript — replacement map, snippets, spoken formatting commands.

**Architecture:** A pure `DictationTransforms` engine (replacements → snippets → formatting) runs in `Orchestrator.process` on the raw transcript before cleanup; a `preserveStructure` flag stops the cleanup LLM from flattening produced line breaks. Settings holds the two maps + a formatting toggle, edited via the existing dictionary-editor UI pattern.

**Tech Stack:** Swift 6 (`.v5`), SwiftUI + AppKit, SPM (zero deps), macOS 14+.

## Global Constraints

- No new SPM deps. Build with `swift build`. (Deploy is currently blocked on a keychain "Always Allow" prompt for the "LocalWhisperFlow Dev" key — see below; do NOT ad-hoc sign.)
- Transforms are pure + offline (no LLM/network). Tolerant of empty maps.
- New UI uses existing Settings `Section`/row patterns. Commit after each task.

---

### Task 1: DictationTransforms + transformtest

**Files:**
- Create: `app/Sources/LocalWhisperFlow/DictationTransforms.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `transformtest`)

**Interfaces:**
- Produces: `DictationTransforms.{apply,applyMap,applyFormatting}`.

- [ ] **Step 1: Write `DictationTransforms.swift`**

```swift
import Foundation

/// Deterministic, offline transforms applied to every transcript:
/// replacement map → snippet expansion → spoken formatting commands.
/// Pure + fully testable; no LLM, no network.
enum DictationTransforms {
    /// Ordered pipeline. Empty maps / disabled formatting are no-ops.
    static func apply(_ text: String, replacements: [String: String],
                      snippets: [String: String], formatting: Bool) -> String {
        var out = applyMap(text, replacements)
        out = applyMap(out, snippets)
        if formatting { out = applyFormatting(out) }
        return out
    }

    /// Whole-phrase, case-insensitive find→replace. Longest keys first so
    /// multi-word triggers beat their prefixes. Empty keys are skipped.
    static func applyMap(_ text: String, _ map: [String: String]) -> String {
        guard !map.isEmpty else { return text }
        var out = text
        for key in map.keys.sorted(by: { $0.count > $1.count }) {
            let trimmed = key.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let val = map[key] else { continue }
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: key) + "\\b"
            out = out.replacingOccurrences(
                of: pattern,
                with: NSRegularExpression.escapedTemplate(for: val),
                options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// Multi-word structural commands only (low ambiguity). Longer phrases first.
    private static let commands: [(String, String)] = [
        ("new paragraph", "\n\n"),
        ("new line", "\n"),
        ("bullet point", "\n- "),
        ("new bullet", "\n- "),
    ]

    static func applyFormatting(_ text: String) -> String {
        var out = text
        for (phrase, repl) in commands {
            let pattern = "\\s*\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b\\s*"
            out = out.replacingOccurrences(
                of: pattern,
                with: NSRegularExpression.escapedTemplate(for: repl),
                options: [.regularExpression, .caseInsensitive])
        }
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
```

- [ ] **Step 2: Add `transformtest` to `main.swift`** (after the `convtest` block)

```swift
if args.count >= 2, args[1] == "transformtest" {
    // Replacements: case-insensitive, whole word.
    guard DictationTransforms.applyMap("I use Alamo daily", ["Alamo": "Ollama"]) == "I use Ollama daily",
          DictationTransforms.applyMap("i use alamo daily", ["Alamo": "Ollama"]) == "i use Ollama daily" else {
        print("TRANSFORM TEST FAILED: replacements"); exit(1)
    }
    // Snippet expansion + longest-key-first precedence.
    let m = DictationTransforms.applyMap("send my email now", ["email": "XXX", "my email": "me@x.com"])
    guard m == "send me@x.com now" else { print("TRANSFORM TEST FAILED: precedence \(m)"); exit(1) }
    // Spoken formatting.
    guard DictationTransforms.applyFormatting("buy milk new line buy eggs new paragraph done")
            == "buy milk\nbuy eggs\n\ndone" else {
        print("TRANSFORM TEST FAILED: formatting newline/paragraph"); exit(1)
    }
    guard DictationTransforms.applyFormatting("groceries bullet point milk bullet point eggs")
            == "groceries\n- milk\n- eggs" else {
        print("TRANSFORM TEST FAILED: formatting bullets"); exit(1)
    }
    // Full pipeline.
    let full = DictationTransforms.apply("I use Alamo new line send my email",
        replacements: ["Alamo": "Ollama"], snippets: ["my email": "me@x.com"], formatting: true)
    guard full == "I use Ollama\nsend me@x.com" else { print("TRANSFORM TEST FAILED: apply \(full)"); exit(1) }
    print("TRANSFORM TEST PASSED")
    exit(0)
}
```

- [ ] **Step 3: Build + run** — `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow transformtest` → `TRANSFORM TEST PASSED`.

- [ ] **Step 4: Commit** — `git add -A && git commit -m "feat: DictationTransforms — replacements, snippets, spoken formatting + transformtest"`

---

### Task 2: Wire transforms into the pipeline (Settings + cleanup + Orchestrator)

**Files:**
- Modify: `Settings.swift`, `OllamaClient.swift`, `Orchestrator.swift`

**Interfaces:**
- Consumes: `DictationTransforms.apply`.
- Produces: `Settings.{replacements,snippets,spokenFormatting}`, `cleanup(... preserveStructure:)`.

- [ ] **Step 1: Add Settings properties** — near `appStyles` add two JSON-backed dicts:

```swift
    /// Always-applied text fixes: misheard phrase → correction.
    @Published var replacements: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(replacements) {
                UserDefaults.standard.set(String(data: data, encoding: .utf8), forKey: "replacements")
            }
        }
    }
    /// Trigger phrase → expansion.
    @Published var snippets: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(snippets) {
                UserDefaults.standard.set(String(data: data, encoding: .utf8), forKey: "snippets")
            }
        }
    }
    /// Honor spoken structural commands ("new line", "bullet point", …).
    @Published var spokenFormatting: Bool {
        didSet { UserDefaults.standard.set(spokenFormatting, forKey: "spokenFormatting") }
    }
```
and in `init()` (near `appStyles` decode):
```swift
        spokenFormatting = d.object(forKey: "spokenFormatting") as? Bool ?? true
        func decodeMap(_ key: String) -> [String: String] {
            guard let raw = d.string(forKey: key), let data = raw.data(using: .utf8),
                  let m = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
            return m
        }
        replacements = decodeMap("replacements")
        snippets = decodeMap("snippets")
```
(Place the three assignments before the `appStyles` block if `decodeMap` ordering matters; they are independent, so any position in `init` after `let d` works. Assign `spokenFormatting`, `replacements`, `snippets` before the final `appStyles` if/else is fine.)

- [ ] **Step 2: Add `preserveStructure` to `OllamaClient.cleanup`** — change the signature and prompt:

```swift
    func cleanup(transcript: String, model: String,
                 appName: String? = nil, appStyle: String? = nil,
                 styleGuide: String = "", smartLists: Bool = false,
                 preserveStructure: Bool = false) async throws -> Result {
        var system = Self.cleanupSystemPrompt
        if preserveStructure {
            system += "\n\nKeep all existing line breaks and list structure exactly as given; do not merge lines."
        }
        if smartLists {
```
(the rest of the body is unchanged.)

- [ ] **Step 3: Apply transforms in `Orchestrator.process`** — replace the STT-empty-guard-through-cleanup region. Find:

```swift
            status = .transcribing
            let stt = try await whisper.transcribe(wavFile: wav)
            guard !stt.text.isEmpty else {
                try? FileManager.default.removeItem(at: wav)
                status = .idle
                return
            }
            if command {
                try? FileManager.default.removeItem(at: wav)
                await runCommand(instruction: stt.text, sttSeconds: stt.seconds)
                return
            }

            var cleaned: String?
            var llmSeconds = 0.0
            if settings.cleanupEnabled {
                status = .cleaning
                let c = try await ollama.cleanup(
                    transcript: stt.text, model: settings.ollamaModel,
                    appName: targetApp, appStyle: settings.style(forApp: targetApp),
                    styleGuide: settings.styleGuide, smartLists: settings.smartLists)
                cleaned = c.text
                llmSeconds = c.seconds
            }

            status = .injecting
            let toInsert = cleaned ?? stt.text
```
Replace with (transforms applied to raw; `text` flows everywhere downstream):

```swift
            status = .transcribing
            let stt = try await whisper.transcribe(wavFile: wav)
            guard !stt.text.isEmpty else {
                try? FileManager.default.removeItem(at: wav)
                status = .idle
                return
            }
            if command {
                try? FileManager.default.removeItem(at: wav)
                await runCommand(instruction: stt.text, sttSeconds: stt.seconds)
                return
            }

            // Deterministic dictation transforms (fixes, snippets, formatting).
            let text = DictationTransforms.apply(
                stt.text, replacements: settings.replacements,
                snippets: settings.snippets, formatting: settings.spokenFormatting)

            var cleaned: String?
            var llmSeconds = 0.0
            if settings.cleanupEnabled {
                status = .cleaning
                let c = try await ollama.cleanup(
                    transcript: text, model: settings.ollamaModel,
                    appName: targetApp, appStyle: settings.style(forApp: targetApp),
                    styleGuide: settings.styleGuide, smartLists: settings.smartLists,
                    preserveStructure: text.contains("\n"))
                cleaned = c.text
                llmSeconds = c.seconds
            }

            status = .injecting
            let toInsert = cleaned ?? text
```
Then, further down, change the two remaining uses of `stt.text` to `text` so history + coach see the transformed transcript:
- `let id = try history?.insert(raw: stt.text, ...)` → `raw: text`
- `if settings.coachEnabled, let id, Self.isMostlyEnglish(stt.text) { runCoach(id: id, transcript: stt.text) }` → use `text` in both the check and the call.
(Leave the `stt.seconds` argument untouched.)

- [ ] **Step 4: Build + regression** — `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow transformtest && .build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys;print(json.load(sys.stdin).get('result'))"` → `Build complete!`, `TRANSFORM TEST PASSED`, `ALL STAGES PASSED`.

- [ ] **Step 5: Commit** — `git add -A && git commit -m "feat: apply dictation transforms in pipeline + preserveStructure cleanup flag"`

---

### Task 3: Settings UI — editors + toggle

**Files:**
- Modify: `Views/DashboardView.swift` (SettingsTab)

- [ ] **Step 1: Add editor state** — near the existing `@State private var newAppName` in `SettingsTab`:
```swift
    @State private var newReplaceKey = ""
    @State private var newSnippetKey = ""
```

- [ ] **Step 2: Add two Sections + toggle** — after the "Per-app tone" `Section`, insert:

```swift
            Section("Text substitutions") {
                Toggle("Spoken formatting commands", isOn: $settings.spokenFormatting)
                Text("Say \"new line\", \"new paragraph\", or \"bullet point\" to add structure.")
                    .font(.caption).foregroundStyle(.secondary)

                Text("Replacements (fix mis-hearings)").font(.caption).foregroundStyle(.secondary)
                ForEach(settings.replacements.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).frame(width: 110, alignment: .leading)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        TextField("replacement", text: Binding(
                            get: { settings.replacements[key] ?? "" },
                            set: { settings.replacements[key] = $0 }))
                        Button { settings.replacements.removeValue(forKey: key) } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Heard as (e.g. Alamo)", text: $newReplaceKey).frame(width: 160)
                    Button("Add replacement") {
                        let k = newReplaceKey.trimmingCharacters(in: .whitespaces)
                        guard !k.isEmpty else { return }
                        settings.replacements[k] = ""
                        newReplaceKey = ""
                    }
                }

                Text("Snippets (expand phrases)").font(.caption).foregroundStyle(.secondary)
                ForEach(settings.snippets.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).frame(width: 110, alignment: .leading)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        TextField("expansion", text: Binding(
                            get: { settings.snippets[key] ?? "" },
                            set: { settings.snippets[key] = $0 }))
                        Button { settings.snippets.removeValue(forKey: key) } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Trigger (e.g. my email)", text: $newSnippetKey).frame(width: 160)
                    Button("Add snippet") {
                        let k = newSnippetKey.trimmingCharacters(in: .whitespaces)
                        guard !k.isEmpty else { return }
                        settings.snippets[k] = ""
                        newSnippetKey = ""
                    }
                }
            }
```

- [ ] **Step 2b: Verify anchor** — confirm the "Per-app tone" `Section { … }` closes just before this insertion (it ends with the "…adapts its tone automatically." caption + `}`). Insert the new `Section` immediately after that closing brace.

- [ ] **Step 3: Build** — `swift build 2>&1 | tail -1` → `Build complete!`

- [ ] **Step 4: Commit** — `git add -A && git commit -m "feat: Settings — replacements + snippets editors + spoken-formatting toggle"`

---

### Task 4: Verify, README, deploy

- [ ] **Step 1: Full suite**
```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
for t in transformtest nudgetest convtest liststest sm2test; do .build/debug/LocalWhisperFlow $t | tail -1; done
.build/debug/LocalWhisperFlow learntest | tail -1
.build/debug/LocalWhisperFlow quiztest | tail -1
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys;print(json.load(sys.stdin).get('result'))"
```
Expected: all `… PASSED` + `ALL STAGES PASSED`.

- [ ] **Step 2: README** — add a "Text power" bullet (replacements, snippets, spoken formatting commands) under the dictation triggers section; add `transformtest` to the Testing list.

- [ ] **Step 3: Release build** — `swift build -c release --package-path app 2>&1 | tail -1`.

- [ ] **Step 4: Deploy (BLOCKED on keychain).** The re-sign needs a one-time "Always Allow" click for the "LocalWhisperFlow Dev" key. Once the user authorizes it:
```bash
cd "$HOME/local-whisper-flow"
cp app/.build/release/LocalWhisperFlow LocalWhisperFlow.app/Contents/MacOS/LocalWhisperFlow
codesign --force -s "LocalWhisperFlow Dev" LocalWhisperFlow.app
rm -rf /Applications/LocalWhisperFlow.app && cp -R LocalWhisperFlow.app /Applications/
pkill -f "LocalWhisperFlow.app"; sleep 1; open /Applications/LocalWhisperFlow.app
```
Do NOT ad-hoc sign as a workaround (orphans TCC grants).

- [ ] **Step 5: Commit** — `git add -A && git commit -m "docs: Dictation Power — README"`

---

## Self-review

- **Spec coverage:** A1 replacements + A2 snippets = `applyMap` (Task 1) wired in Task 2; A3 formatting = `applyFormatting` (Task 1); Settings UI = Task 3; A4 streaming deferred.
- **Type consistency:** `cleanup(... preserveStructure:)` default keeps `Orchestrator`'s other callers valid. `settings.replacements/snippets/spokenFormatting` used consistently. `DictationTransforms` signatures match across tasks.
- **Placeholders:** none.
- **Risk:** cleanup LLM could still reflow structure despite `preserveStructure`; mitigated (deterministic transform runs first, and the user can disable cleanup for structured dictation). Documented.
