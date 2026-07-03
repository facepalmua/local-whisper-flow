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

## One-time setup (~2 minutes)

Dependencies are already installed (`brew install whisper-cpp ollama`,
models pulled, whisper models in `~/Library/Application Support/LocalWhisperFlow/models/`).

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

- **History** — every dictation: raw transcript vs cleaned text, timings, the
  app it was typed into, and the **English Coach** panel: what you said,
  the correction, and a one-line explanation why. A 🎓 icon marks analyzed entries.
- **Settings** — Whisper model (base = fastest / small = recommended),
  Ollama model (any pulled model; gemma2:9b default), cleanup on/off,
  coach on/off, permission status.

## Repository layout

```
LocalWhisperFlow.app     ← the built app (rebuild: app/build-app.sh)
app/                     ← Swift package source
  Sources/LocalWhisperFlow/
    main.swift             entry point + selftest dispatch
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
# exit 0 + JSON report = every stage passed
```

Test audio is generated with macOS TTS (`say`) — see `spike/testdata/`.

## Measured performance (M1 Pro, 32 GB)

| Stage | warm | notes |
|---|---|---|
| STT (whisper-server, small.en) | 0.4–0.7 s | model resident in RAM, Metal |
| Cleanup (gemma2:9b) | 2–7 s | first call after idle reloads model (~20 s) |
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
