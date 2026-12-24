# LocalWhisperFlow

A fully-local Wispr Flow clone for macOS: hold a key, speak into **any** app,
release — cleaned-up text appears at your cursor. Plus an **English coach** that
explains your grammar and word-choice mistakes after every dictation.

Everything runs on this Mac. No cloud, no subscription, no audio leaves the machine.

```
Hold Right ⌥ → speak → release
     │
     ▼
AVAudioEngine (16 kHz WAV)
     │
     ▼
whisper-server :8910          ← local STT (whisper.cpp, Metal GPU, ~0.5 s)
     │  raw transcript
     ▼
Ollama :11434  (gemma2:9b)    ← removes filler, fixes grammar (~2-7 s)
     │  cleaned text
     ▼
Pasteboard + Cmd+V into the frontmost app
     │
     ▼
History (SQLite) → background English-coach pass → Dashboard
```

## Installation

**Fresh install?** See **[INSTALL.md](INSTALL.md)** — a step-by-step guide designed to be
run by an AI coding agent (Claude Code, etc.). Clone this repo, open it with your agent,
and ask it to *"install this app following INSTALL.md"*; it handles the dependencies,
model downloads, and build, and walks you through the macOS permission steps. (You can also
follow INSTALL.md by hand.)

The quick version: `brew install whisper-cpp ollama` → `ollama pull gemma2:9b` → download a
whisper model into `~/Library/Application Support/LocalWhisperFlow/models/` → `./app/build-app.sh`.

## One-time setup (once dependencies are installed)

1. **Launch** — double-click `LocalWhisperFlow.app` (or `open LocalWhisperFlow.app`).
   A mic icon appears in the menu bar. The app starts whisper-server and Ollama
   automatically if they aren't running.
2. **Microphone permission** — the first time you hold Right ⌥, macOS asks for
   mic access. Click Allow.
3. **Accessibility permission** (needed to type text into other apps) —
   menu bar icon → Open Dashboard → Settings → "Grant Accessibility permission…",
   then enable LocalWhisperFlow in System Settings → Privacy & Security →
   Accessibility.
4. Click into any text field, **hold Right ⌥ (the option key right of the
   spacebar), speak, release**. Cleaned text appears.

> Rebuilding the app resets the ad-hoc code signature; if paste stops working
> after a rebuild, re-tick the app in Accessibility settings.

## Dashboard

Menu bar icon → **Open Dashboard**.

- **Today**: your next lesson, daily goal, streak and XP, and the course as a path:
  8 units, 32 three-minute lessons (choose, fix, build, listen, speak). Marking is
  instant and offline. A missed sentence returns before the lesson ends and becomes a
  review card. The **1-minute talk** counts "like", "you know" and words per minute.
- **My plan**: weekly XP, talk trend and, if you add
  `~/Library/Application Support/LocalWhisperFlow/plan.json`, your own numbers, unit
  order and examples (format: `PersonalPlan` in `Course.swift`). It never leaves the Mac.
- **History** — every dictation: raw transcript vs cleaned text, timings, the
  app it was typed into, and the **English Coach** panel: what you said,
  the correction, and a one-line explanation why. A 🎓 icon marks analyzed entries.
  With **real-time coach nudges** on (Settings → cleanup), the single most useful
  correction also flashes in the floating overlay right after your text lands
  (English only, throttled to once per ~45 s). Toggle it off any time.
- **Practice** — the exercise library:
  - *Review N due cards*: spaced repetition (SM-2). Cards you've missed
    resurface on a schedule; grade each **Again / Good / Easy** and the app
    picks the next review date. Also drives the practice-reminder popup.
  - *Pronunciation drills*: read Ukrainian→English minimal pairs aloud
    (th, w/v, ship/sheep, …); the app records and scores each sound, and
    recommends your weakest category.
  - *Adaptive quiz*: difficulty scales to a CEFR level (A2/B1/B2) derived
    from your recent quiz accuracy + mistakes trend.
  - *Progress strip*: words dictated (7d), mistakes/100 words with trend,
    day streak, lessons completed, 14-day mini chart.
  - *My lessons*: AI-curated themed mini-lessons (rule explanation → your
    cards → exercises → mark complete). "Build my lessons" scores every
    card on 4 criteria (repetition, real-mistake-vs-artifact, business
    value, rule generality); cards under 40 are hidden (restorable), the
    rest become lessons.
  - *Conversation practice*: chat with your coach (Claude **Opus** via your Max
    subscription when the lesson engine is Claude, else local Ollama). Pick a
    topic, then speak or type; it replies naturally, ends with a question to keep
    you going, and gently corrects one thing per turn. Corrections feed your
    vocabulary and the session counts toward your streak.
  - *Cards / vocabulary / quiz / speaking* as before, now keyboard-driven.
- **Lists** — dictate list-like speech and get a structured list. With
  **Smart lists** on (Settings → cleanup), dictating "grab three things:
  milk for the cakes, eggs for breakfast, white bread" inserts as clean
  bullets. The Lists tab holds named, checkable lists: create one, **add
  by voice** (records a short window → transcribes → parses items + notes),
  or check items off. Any History entry has **Save as list** to file its
  text into a new list.
- **Settings** — Lesson engine (Claude Opus 4.8 via your **Claude Code Max
  subscription** — headless `claude -p`, never an API key — or fully-local
  Ollama; "Connect & test" button verifies), text size, Whisper model,
  Ollama model, cleanup/coach toggles, permission status.

### Keyboard map

| Where | Keys |
|---|---|
| Tabs | ⌘1 Today · ⌘2 Practice · ⌘3 My plan · ⌘4 History · ⌘5 Lists · ⌘6 Settings |
| Quiz / lesson exercises | 1–4 answer · ⏎ next |
| Card practice | ␣ reveal · ⏎ got it · A again |
| Speaking practice | R record/stop · ⏎ next · A retry |
| Any sheet | Esc close |

### Dictation triggers

- **Dictate**: hold **Right ⌥** or **Right ⌃**, speak, release.
- **Hands-free**: double-tap Right ⌥ or Right ⌃, talk, tap once to stop.
- **Live typing** (Settings → Speed and typing): words appear at your
  cursor about 2 seconds after you say them. When you release the key, the text is
  corrected in place. Click or type meanwhile and nothing is deleted: only the missing
  words are added. Switch to another app and nothing is typed there: the text waits on
  the clipboard (⌘V).
- Press the key again while the last text is still being worked on: the app listens right away.
- **Command mode**: hold **Right ⌃ + Shift**, speak an instruction ("make
  this more formal", "translate to English") — transforms the selected text,
  or writes new text if nothing is selected.
- Optional **Shift+Caps Lock** toggle (press once to start, again to stop).

### Text power

Every transcript runs through deterministic, offline transforms (Settings →
Text substitutions):

- **Names it must get right** — whisper is told your names, then sound-alikes,
  known mishearings and neighbour rules are fixed. Teach one from any History entry.
  Stored in `~/Library/Application Support/LocalWhisperFlow/glossary.json`.
- **Replacements** — always-applied fixes for recurring mis-hearings (e.g.
  "Alamo" → "Ollama"). Whole-phrase, case-insensitive.
- **Snippets** — trigger phrase → expansion (e.g. "my work email" →
  your address).
- **Spoken formatting** — say **"new line"**, **"new paragraph"**, or
  **"bullet point"** and the inserted text gets real structure. Toggle off any
  time. (Cleanup is told to preserve the line breaks you dictate.)

### Speed

- Speech is transcribed and cleaned **phrase by phrase while you talk**; only the last
  phrase is left when you stop. Cleanup modes: Instant (no model), Balanced (default,
  waits at most 1.5 s for the model after transcription) and Polished (always waits).
- The Ollama model is kept **warm** (`keep_alive`) and pre-loaded when the app
  starts, so dictations don't pay a cold-start reload.
- **Short, clean phrases skip the LLM cleanup** and paste immediately (Settings →
  "Skip cleanup for very short phrases"). Longer or filler-laden speech still
  gets cleaned.

## Repository layout

```
LocalWhisperFlow.app     ← the built app (rebuild: app/build-app.sh)
app/                     ← Swift package source
  Sources/LocalWhisperFlow/
    main.swift             entry point + selftest dispatch
    SpeechSegmenter.swift  finds pauses; DictationSession.swift runs phrases in order
    Glossary.swift         names; QuickPolish.swift is the offline tidy-up
    Course.swift           lessons + marking (content: app/tools/build-course.py)
    Orchestrator.swift     hotkey → record → STT → cleanup → inject → history
    AudioRecorder.swift    AVAudioEngine → 16 kHz mono WAV
    HotkeyManager.swift    Right-Option hold-to-talk (NSEvent monitors)
    WhisperClient.swift    HTTP → whisper-server :8910
    OllamaClient.swift     HTTP → Ollama :11434 (cleanup prompt, injection-guarded)
    CoachService.swift     grammar/word-choice feedback, tolerant JSON parsing
    TextInjector.swift     pasteboard + CGEvent Cmd+V, clipboard restore
    HistoryStore.swift     SQLite (system libsqlite3)
    ServerManager.swift    spawns/monitors whisper-server + ollama
    Views/                 SwiftUI dashboard (history, coach panel, settings)
spike/                   ← Phase 0 proof: ./dictate.py --mic 5
models/                  ← ggml whisper models (symlinked into App Support)
```

## Testing

Headless end-to-end test of every non-UI component
(servers → STT → cleanup → history → coach):

```bash
cd app && swift build
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav
.build/debug/LocalWhisperFlow speechtest              # names, polish, segmenter, session
.build/debug/LocalWhisperFlow coursetest              # course content, marking, XP, streak
.build/debug/LocalWhisperFlow typetest                # live typing, into its own window
SHOW=1 .build/debug/LocalWhisperFlow pipetest a.wav   # real-time pipeline and wait (FAST=1: no wait)
.build/debug/LocalWhisperFlow snapshot /tmp/shots dark # render every screen to PNG
.build/debug/LocalWhisperFlow sm2test                 # spaced-repetition scheduler
.build/debug/LocalWhisperFlow liststest               # list store CRUD + parser fallback
.build/debug/LocalWhisperFlow transformtest           # replacements/snippets/formatting
.build/debug/LocalWhisperFlow cleanuptest             # skip-cleanup heuristic
.build/debug/LocalWhisperFlow nudgetest               # real-time nudge picker
.build/debug/LocalWhisperFlow convtest [live]         # conversation prompt/parse (+ live round-trip)
.build/debug/LocalWhisperFlow claudetest              # subscription CLI round-trip
.build/debug/LocalWhisperFlow learntest               # store, stats, cards, quiz fallback
.build/debug/LocalWhisperFlow quiztest                # LLM quiz generation
.build/debug/LocalWhisperFlow lessontest ollama       # lesson curation, local engine
.build/debug/LocalWhisperFlow lessontest claude       # lesson curation, Opus engine
# exit 0 on each = every stage passed
```

Unit tests (no microphone, windows, servers or personal data) and the benchmark:

```bash
cd app && ./test.sh
python3 bench/make-audio.py /tmp/lwf-bench                 # 192 clips: macOS voices, clean, fan, talking, quiet
.build/release/LocalWhisperFlow bench /tmp/lwf-bench       # one request per clip: word errors and seconds
LIVE=1 .build/release/LocalWhisperFlow bench /tmp/lwf-bench "a-clean"   # at real speed, through the pipeline
```

The benchmark uses the running whisper-server. `SHOW=1` prints every clip with an error.

Test audio is generated with macOS TTS (`say`) — see `spike/testdata/`.

## Measured performance (M1 Pro, 32 GB)

| Stage | warm | notes |
|---|---|---|
| STT (whisper-server, small.en) | 0.4–0.7 s | model resident in RAM, Metal |
| Cleanup (gemma2:9b) | 2–7 s | first call after idle reloads model (~20 s) |
| **Last word typed after you stop** (live typing) | 0.4–0.8 s | 3–19 s clips |
| Correction in place after that | 3–4 s after you stop | skipped as soon as you type, click or dictate again |
| Wait after you stop, Balanced without live typing | 1.3–2.7 s | 8–32 s clips; the same clips took 3.6–6.0 s in 0.1 |
| Coach (background) | 3–10 s | never blocks dictation |

Ollama unloads models after 5 min idle (`OLLAMA_KEEP_ALIVE`). For always-instant
cleanup: `launchctl setenv OLLAMA_KEEP_ALIVE 24h` before the app starts, or set
it in Settings → a faster model (qwen2.5:7b).

## Design notes

- Two local HTTP servers instead of C bindings — every component is testable
  with `curl`, and the Swift app stays dependency-free (zero SPM packages).
- The coach analyzes the **raw** transcript (your actual spoken words, mistakes
  intact), while the text inserted into your app is the cleaned version.
- Prompt-injection guard: dictated text is wrapped in `<transcript>` delimiters
  so the LLM treats it as data — dictating "ignore previous instructions" gets
  cleaned up, not obeyed.
- gemma2:9b emits imperfect JSON (trailing commas / whitespace padding in JSON
  mode) — `CoachService.parseTolerantly` extracts + repairs, with a JSON-mode
  retry for other models.
