# Coach & Insight (Direction C) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Add a real-time coach nudge (flash the top correction in the overlay after dictation) and Opus-powered conversation practice (multi-turn voice/text chat that replies and gently corrects).

**Architecture:** Nudge reuses the existing coach pass + `OverlayController`; a pure `NudgePicker` chooses the one correction to show, throttled in `Orchestrator`. Conversation uses a new engine-agnostic `ConversationService` (folds dialogue into one prompt per turn — no `LearningEngine` protocol change) driving a new `ConversationView` sheet reached from the Learn tab.

**Tech Stack:** Swift 6 (`.v5` language mode), SwiftUI + AppKit, SPM (zero deps), macOS 14+, whisper-server + Ollama/Claude-CLI.

## Global Constraints

- No new SPM dependencies. Build with `swift build`; deploy with release build + `codesign --force -s "LocalWhisperFlow Dev"` **without `--deep`**.
- Claude = the Max-subscription CLI via `ClaudeCodeEngine` only. NEVER an API key.
- All new UI uses `Theme` tokens + `LWFPrimaryButton`/`LWFSecondaryButton`, light scheme.
- Tolerant LLM JSON via `LLMJSON` — never assume well-formed output.
- Commit after each task.

---

### Task 1: NudgePicker + nudgetest

**Files:**
- Create: `app/Sources/LocalWhisperFlow/NudgePicker.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `nudgetest` dispatch)

**Interfaces:**
- Consumes: `CoachService.Feedback` (`.grammar: [GrammarItem{quote,correction,explanation}]`, `.word_choice: [WordChoiceItem{quote,better,explanation}]`).
- Produces: `Nudge{quote,fixed,note,kind}` with `overlayText`; `NudgePicker.pick(_:) -> Nudge?`.

- [ ] **Step 1: Write `NudgePicker.swift`**

```swift
import Foundation

/// The single most useful correction from a coach pass, formatted for the
/// floating overlay. Pure + testable.
struct Nudge: Equatable {
    enum Kind: Equatable { case grammar, wordChoice }
    let quote: String
    let fixed: String
    let note: String
    let kind: Kind

    /// Compact overlay line, e.g. "I went (past tense)  ✎ use past for yesterday".
    var overlayText: String {
        let base = note.isEmpty ? fixed : "\(fixed)  ✎ \(note)"
        return base.count > 110 ? String(base.prefix(109)) + "…" : base
    }
}

enum NudgePicker {
    /// Grammar outranks word-choice (matters more day to day); nil if clean.
    static func pick(_ f: CoachService.Feedback) -> Nudge? {
        if let g = f.grammar.first {
            return Nudge(quote: g.quote, fixed: g.correction, note: g.explanation, kind: .grammar)
        }
        if let w = f.word_choice.first {
            return Nudge(quote: w.quote, fixed: w.better, note: w.explanation, kind: .wordChoice)
        }
        return nil
    }
}
```

- [ ] **Step 2: Add `nudgetest` to `main.swift`** (place after the `sm2test` block, before `learntest`)

```swift
if args.count >= 2, args[1] == "nudgetest" {
    typealias F = CoachService.Feedback
    let g = F.GrammarItem(quote: "I go yesterday", correction: "I went yesterday", explanation: "Use past tense.")
    let w = F.WordChoiceItem(quote: "do a decision", better: "make a decision", explanation: "Collocation.")
    // Grammar outranks word-choice.
    guard let n1 = NudgePicker.pick(F(grammar: [g], word_choice: [w], praise: nil)),
          n1.kind == .grammar, n1.fixed == "I went yesterday",
          n1.overlayText.contains("I went yesterday") else {
        print("NUDGE TEST FAILED: grammar priority"); exit(1)
    }
    // Only word-choice present.
    guard let n2 = NudgePicker.pick(F(grammar: [], word_choice: [w], praise: nil)),
          n2.kind == .wordChoice, n2.fixed == "make a decision" else {
        print("NUDGE TEST FAILED: word-choice fallback"); exit(1)
    }
    // Clean → nil.
    guard NudgePicker.pick(F(grammar: [], word_choice: [], praise: "Great!")) == nil else {
        print("NUDGE TEST FAILED: clean should be nil"); exit(1)
    }
    print("NUDGE TEST PASSED")
    exit(0)
}
```

- [ ] **Step 3: Build + run**

```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
.build/debug/LocalWhisperFlow nudgetest
```
Expected: `Build complete!` then `NUDGE TEST PASSED`.

- [ ] **Step 4: Commit** — `git add -A && git commit -m "feat: NudgePicker — top coach correction for the overlay + nudgetest"`

---

### Task 2: Overlay `showNudge` + 2-line rendering

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/OverlayController.swift`

**Interfaces:**
- Produces: `OverlayController.showNudge(_ nudge: Nudge)`.
- Consumes: `Nudge` (Task 1).

- [ ] **Step 1: Add `showNudge` to `OverlayController`** (after `setPartial`)

```swift
/// Flash a coach correction as an indigo pill; auto-hides after 6s.
/// Never overrides an active recording pill.
func showNudge(_ nudge: Nudge) {
    guard model.symbol != "mic.fill" else { return }
    hideTask?.cancel()
    show(text: nudge.overlayText, symbol: "pencil.and.outline", tint: .indigo)
    hideTask = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        guard !Task.isCancelled else { return }
        self?.hide()
    }
}
```

- [ ] **Step 2: Let the nudge pill wrap to 2 lines** — in `OverlayView.body`, change the `Text(model.text)` modifiers so nudges (symbol `pencil.and.outline`) allow 2 lines:

Replace:
```swift
            Text(model.text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.head)
```
with:
```swift
            Text(model.text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(model.symbol == "pencil.and.outline" ? 2 : 1)
                .truncationMode(model.symbol == "pencil.and.outline" ? .tail : .head)
                .fixedSize(horizontal: false, vertical: true)
```

- [ ] **Step 3: Build** — `swift build 2>&1 | tail -1` → `Build complete!`

- [ ] **Step 4: Commit** — `git add -A && git commit -m "feat: OverlayController.showNudge — indigo 2-line coach pill"`

---

### Task 3: Settings toggle + Orchestrator wiring (nudge goes live)

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Settings.swift`
- Modify: `app/Sources/LocalWhisperFlow/Orchestrator.swift`
- Modify: `app/Sources/LocalWhisperFlow/Views/DashboardView.swift` (SettingsTab)

**Interfaces:**
- Consumes: `NudgePicker.pick`, `OverlayController.showNudge`, `CoachService.Feedback`.

- [ ] **Step 1: Add `nudgeEnabled` to `Settings`** — add the property (near `coachEnabled`):

```swift
    /// Flash the top correction in the overlay right after dictation.
    @Published var nudgeEnabled: Bool {
        didSet { UserDefaults.standard.set(nudgeEnabled, forKey: "nudgeEnabled") }
    }
```
and in `init()` (near the `coachEnabled` line):
```swift
        nudgeEnabled = d.object(forKey: "nudgeEnabled") as? Bool ?? true
```

- [ ] **Step 2: Wire the nudge tail in `Orchestrator.runCoach`** — add a stored property near `lastError`:

```swift
    private var lastNudgeAt: Date?
```
and in `runCoach`, after the existing `learn?.recordVocab(from: feedback)` + `refreshHistory()` lines (still inside the `do`), append:

```swift
                if settings.nudgeEnabled, let nudge = NudgePicker.pick(feedback),
                   lastNudgeAt.map({ Date().timeIntervalSince($0) > 45 }) ?? true {
                    lastNudgeAt = Date()
                    overlay.showNudge(nudge)
                }
```
(`runCoach`'s closure receives `(feedback, json, _)`; `overlay` and `settings` are existing members.)

- [ ] **Step 3: Add the Settings toggle** — in `DashboardView.swift`, in `SettingsTab`'s cleanup section, next to the existing coach/smart-list toggles, add:

```swift
                    Toggle("Real-time coach nudges", isOn: $settings.nudgeEnabled)
                    Text("Flash the top correction in the overlay after you dictate (English only).")
                        .font(.caption).foregroundStyle(.secondary)
```
(Match the surrounding toggle style; `settings` is the `@ObservedObject`/`@EnvironmentObject` already in `SettingsTab`.)

- [ ] **Step 4: Build + regression** — `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow nudgetest` → `Build complete!`, `NUDGE TEST PASSED`.

- [ ] **Step 5: Commit** — `git add -A && git commit -m "feat: real-time coach nudge — setting + throttled overlay after coach pass"`

---

### Task 4: ConversationService + convtest

**Files:**
- Create: `app/Sources/LocalWhisperFlow/ConversationService.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `convtest`)

**Interfaces:**
- Consumes: `LearningEngine.complete`, `LLMJSON`.
- Produces: `ConvTurn`, `Correction`, `ConversationReply`, `ConversationService.{buildPrompt,parse,reply}`.

- [ ] **Step 1: Write `ConversationService.swift`**

```swift
import Foundation

struct ConvTurn: Equatable {
    enum Role: Equatable { case user, coach }
    let role: Role
    let text: String
}

struct Correction: Codable, Equatable {
    let quote: String
    let fixed: String
    let note: String
}

struct ConversationReply: Codable, Equatable {
    let reply: String
    let correction: Correction?
}

/// Turn-based English conversation practice. Engine-agnostic: folds the running
/// dialogue into ONE prompt per turn (works with single-shot Ollama + Claude CLI).
struct ConversationService {
    static let systemPrompt = """
    You are a warm, encouraging English conversation partner for a non-native \
    speaker. Keep every reply to 1-3 short sentences and ALWAYS end with a \
    question so the conversation keeps going. Correct at most ONE important \
    mistake per turn (grammar or word choice). This is spoken dictation, so \
    IGNORE punctuation, capitalization, apostrophes and filler words — never \
    correct those. Respond with STRICT JSON, exactly this shape:
    {"reply":"your spoken reply","correction":{"quote":"what they said","fixed":"better version","note":"short why, under 15 words"}}
    Set "correction" to null when the learner's English was already fine. JSON only.
    """

    /// Pure: renders history + topic + the new user line into an engine prompt.
    static func buildPrompt(history: [ConvTurn], userText: String, topic: String?) -> String {
        var lines = ["Topic: \((topic?.isEmpty == false) ? topic! : "free conversation")"]
        if history.isEmpty {
            lines.append("The conversation is just starting.")
        } else {
            lines.append("Conversation so far:")
            for t in history { lines.append("\(t.role == .coach ? "Coach" : "You"): \(t.text)") }
        }
        lines.append("The learner just said: \"\(userText)\"")
        lines.append("Reply now as Coach (JSON only).")
        return lines.joined(separator: "\n")
    }

    /// Tolerant parse; nil if unusable (missing/empty reply).
    static func parse(_ raw: String) -> ConversationReply? {
        guard let r: ConversationReply = LLMJSON.decode(raw),
              !r.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return r
    }

    /// Full round-trip. On unparseable output, wraps the raw text as a plain
    /// reply (no correction) so the conversation never dead-ends.
    func reply(history: [ConvTurn], userText: String, topic: String?,
               engine: LearningEngine) async -> ConversationReply {
        let prompt = Self.buildPrompt(history: history, userText: userText, topic: topic)
        guard let raw = try? await engine.complete(system: Self.systemPrompt, user: prompt) else {
            return ConversationReply(reply: "Sorry, I didn't catch that — could you try again?", correction: nil)
        }
        if let parsed = Self.parse(raw) { return parsed }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ConversationReply(reply: clean.isEmpty ? "Tell me more!" : clean, correction: nil)
    }
}
```

- [ ] **Step 2: Add `convtest` to `main.swift`** (place after the `nudgetest` block)

```swift
if args.count >= 2, args[1] == "convtest" {
    let history = [ConvTurn(role: .coach, text: "Hi! How was your day?"),
                   ConvTurn(role: .user, text: "I go to office and have many meeting")]
    let prompt = ConversationService.buildPrompt(history: history, userText: "It was busy", topic: "Small talk")
    guard prompt.contains("Small talk"), prompt.contains("Coach: Hi! How was your day?"),
          prompt.contains("You: I go to office"), prompt.contains("It was busy") else {
        print("CONV TEST FAILED: prompt missing pieces\n\(prompt)"); exit(1)
    }
    print("CONV PROMPT ✓")
    let r1 = ConversationService.parse(#"{"reply":"Nice!","correction":{"quote":"I go","fixed":"I went","note":"past tense"}}"#)
    guard r1?.reply == "Nice!", r1?.correction?.fixed == "I went" else {
        print("CONV TEST FAILED: clean parse \(String(describing: r1))"); exit(1)
    }
    let r2 = ConversationService.parse("```json\n{\"reply\":\"Cool, tell me more?\",\"correction\":null}\n```")
    guard r2?.reply == "Cool, tell me more?", r2?.correction == nil else {
        print("CONV TEST FAILED: fenced/null parse \(String(describing: r2))"); exit(1)
    }
    guard ConversationService.parse("i have no json for you") == nil else {
        print("CONV TEST FAILED: garbage should be nil"); exit(1)
    }
    print("CONV PARSE ✓")
    print("CONV TEST PASSED")
    exit(0)
}
```

- [ ] **Step 3: Build + run** — `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow convtest` → `CONV TEST PASSED`.

- [ ] **Step 4: Commit** — `git add -A && git commit -m "feat: ConversationService — prompt build + tolerant reply parse + convtest"`

---

### Task 5: ConversationView

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Views/ConversationView.swift`

**Interfaces:**
- Consumes: `ConversationService`, `ConvTurn`, `Correction`, `EngineRouter.current()`, `AudioRecorder`, `WhisperClient`, `Orchestrator.learn`, `Theme`, `LWFPrimaryButton`/`LWFSecondaryButton`.

- [ ] **Step 1: Write `Views/ConversationView.swift`**

```swift
import SwiftUI

/// Multi-turn English conversation practice with the learning engine (Opus
/// preferred). Replies naturally, corrects one thing per turn; corrections
/// feed the vocab table and the session counts as practice.
struct ConversationView: View {
    @EnvironmentObject var orch: Orchestrator
    @Environment(\.dismiss) private var dismiss

    @State private var topic: String?
    @State private var started = false
    @State private var turns: [ConvTurn] = []
    @State private var corrections: [Int: Correction] = [:]  // user-turn index → correction
    @State private var input = ""
    @State private var thinking = false
    @State private var recorder = AudioRecorder()
    @State private var recording = false

    private let service = ConversationService()
    private var engine: LearningEngine { EngineRouter.current() }
    private var engineLabel: String { engine.name == "claude" ? "Opus" : "the local model" }

    private var topics: [String] {
        var t = ["Free chat", "Small talk", "Business meeting", "About my work"]
        if let focus = Settings.shared.focusTopics.split(separator: ",").first
            .map({ $0.trimmingCharacters(in: .whitespaces) }), !focus.isEmpty {
            t.append(focus.capitalized)
        }
        return t
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !started { topicPicker } else { transcript; inputBar }
        }
        .frame(width: 560, height: 620)
        .background(Theme.canvas)
    }

    private var header: some View {
        HStack {
            Label("Conversation practice", systemImage: "bubble.left.and.bubble.right.fill").font(.headline)
            Spacer()
            Text("Chatting with \(engineLabel)").font(.caption).foregroundStyle(.secondary)
            Button("Done") { finish() }.keyboardShortcut(.cancelAction)
        }.padding(16)
    }

    private var topicPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pick something to talk about").font(Theme.sectionTitle)
            Text("Your coach chats with you and gently corrects one thing per reply.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(topics, id: \.self) { t in
                Button { start(topic: t) } label: {
                    HStack {
                        Text(t).foregroundStyle(Theme.text)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.black.opacity(0.05)))
                }.buttonStyle(.plain)
            }
            Spacer()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(turns.enumerated()), id: \.offset) { idx, turn in
                        bubble(turn, correction: corrections[idx]).id(idx)
                    }
                    if thinking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Coach is typing…").font(.caption).foregroundStyle(.secondary)
                        }.id(-1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: turns.count) { _, _ in
                withAnimation { proxy.scrollTo(turns.count - 1, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ turn: ConvTurn, correction: Correction?) -> some View {
        let isUser = turn.role == .user
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 5) {
                Text(turn.text)
                    .foregroundStyle(isUser ? Color.white : Theme.text)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(isUser ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card)))
                if let c = correction {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("✎ \(c.fixed)").font(.caption.weight(.semibold)).foregroundStyle(Theme.accentDeep)
                        if !c.note.isEmpty { Text(c.note).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.10)))
                }
            }
            if !isUser { Spacer(minLength: 40) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Type your reply…", text: $input, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
                .onSubmit(send).disabled(thinking)
            Button { toggleRecord() } label: {
                Image(systemName: recording ? "stop.circle.fill" : "mic.fill")
            }.buttonStyle(LWFSecondaryButton()).disabled(thinking)
            Button("Send", action: send)
                .buttonStyle(LWFPrimaryButton())
                .disabled(thinking || input.trimmingCharacters(in: .whitespaces).isEmpty)
        }.padding(12)
    }

    // MARK: actions

    private func start(topic: String) {
        self.topic = (topic == "Free chat") ? nil : topic
        started = true
        thinking = true
        Task {
            let opener = await service.reply(history: [], userText: "(start the conversation)",
                                             topic: self.topic, engine: engine)
            await MainActor.run {
                turns.append(ConvTurn(role: .coach, text: opener.reply))  // ignore opener correction
                thinking = false
            }
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !thinking else { return }
        input = ""
        let userIdx = turns.count
        let history = turns              // history = everything before this user line
        turns.append(ConvTurn(role: .user, text: text))
        thinking = true
        Task {
            let r = await service.reply(history: history, userText: text, topic: topic, engine: engine)
            await MainActor.run {
                if let c = r.correction { corrections[userIdx] = c }
                turns.append(ConvTurn(role: .coach, text: r.reply))
                thinking = false
            }
        }
    }

    private func toggleRecord() { recording ? stopRecord() : startRecord() }

    private func startRecord() {
        do { try recorder.start(); recording = true } catch { recording = false }
    }

    private func stopRecord() {
        recording = false
        guard let (wav, _) = recorder.stop() else { return }
        Task {
            defer { try? FileManager.default.removeItem(at: wav) }
            let text = (try? await WhisperClient().transcribe(wavFile: wav))?.text ?? ""
            await MainActor.run { if !text.isEmpty { input = text } }
        }
    }

    private func finish() {
        if turns.contains(where: { $0.role == .user }) {
            orch.learn?.logPractice(kind: "conversation")
            for c in corrections.values {
                orch.learn?.recordVocab(word: c.quote, better: c.fixed, explanation: c.note, kind: "conversation")
            }
        }
        dismiss()
    }
}
```

- [ ] **Step 2: Build** — `swift build 2>&1 | tail -1` → `Build complete!`

- [ ] **Step 3: Commit** — `git add -A && git commit -m "feat: ConversationView — topic picker, chat bubbles, voice input, inline corrections"`

---

### Task 6: Learn tab entry point

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Views/LearnView.swift`

- [ ] **Step 1: Add state** — with the other `@State` vars in `LearnView`:
```swift
    @State private var conversing = false
```

- [ ] **Step 2: Add the card** — right after `if let s = stats { ProgressStripView(stats: s) }` (the progress strip), insert:

```swift
                // ── Conversation practice ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Conversation practice", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(Theme.sectionTitle)
                        Text("Chat with your coach — it replies and corrects you gently.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Start conversation") { conversing = true }
                            .buttonStyle(LWFPrimaryButton())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
```

- [ ] **Step 3: Add the sheet** — alongside the other `.sheet` modifiers at the bottom of `body`:
```swift
        .sheet(isPresented: $conversing, onDismiss: reload) {
            ConversationView().environmentObject(orch)
        }
```

- [ ] **Step 4: Build** — `swift build 2>&1 | tail -1` → `Build complete!`

- [ ] **Step 5: Commit** — `git add -A && git commit -m "feat: Learn tab — Conversation practice card + sheet"`

---

### Task 7: Verify, README, deploy

**Files:**
- Modify: `README.md`, deploy via `LocalWhisperFlow.app`.

- [ ] **Step 1: Full headless suite**
```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
.build/debug/LocalWhisperFlow nudgetest
.build/debug/LocalWhisperFlow convtest
.build/debug/LocalWhisperFlow liststest | tail -1
.build/debug/LocalWhisperFlow sm2test
.build/debug/LocalWhisperFlow learntest | tail -1
.build/debug/LocalWhisperFlow quiztest | tail -1
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys;print(json.load(sys.stdin).get('result'))"
```
Expected: `NUDGE TEST PASSED`, `CONV TEST PASSED`, `LIST TEST PASSED`, `SM2 TEST PASSED`, `LEARN TEST PASSED`, `QUIZ TEST PASSED`, `ALL STAGES PASSED`.

- [ ] **Step 2: README** — under the dashboard/Learn description add: real-time coach nudge (overlay flash of the top correction; Settings toggle) and Conversation practice (Learn tab; Opus/local; voice or text; gentle corrections feed vocab). Add `nudgetest` and `convtest` to the Testing list.

- [ ] **Step 3: Release build + deploy**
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

- [ ] **Step 4: Manual smoke (user-assisted):** dictate an English sentence with a mistake → nudge pill appears; Learn → Start conversation → pick a topic → speak/type a few turns → replies + one correction each; Done → vocab/practice updated.

- [ ] **Step 5: Commit** — `git add -A && git commit -m "docs: Coach & Insight — README, deploy"`

---

## Self-review

- **Spec coverage:** C1 nudge = Tasks 1-3; C2 conversation = Tasks 4-6; verify/docs/deploy = Task 7. C3 (CEFR report) intentionally out of scope.
- **Type consistency:** `NudgePicker.pick` reads `CoachService.Feedback` fields (`grammar[].correction`, `word_choice[].better`) as defined in `CoachService.swift`. `recordVocab(word:better:explanation:kind:)` and `logPractice(kind:)` match `LearnStore.swift`. `OverlayController` uses existing `model`/`hideTask`/`show`/`hide`. `EngineRouter.current()` returns `LearningEngine`. `AudioRecorder.start()`/`stop()` and `WhisperClient.transcribe(wavFile:)` match `ListsView` usage.
- **Placeholders:** none — every step has full code.
- **Risk note:** conversation depends on a running engine (Ollama or Claude CLI); `reply` degrades gracefully to a canned line if the engine errors, so the UI never hangs.
