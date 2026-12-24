# Installing LocalWhisperFlow — agent-guided setup

> **This guide is written for an AI coding agent** (e.g. Claude Code, Cursor, Codex) to
> follow step by step and install LocalWhisperFlow on the user's Mac. If you're a human,
> you can follow it too — run the commands yourself and do the manual steps.
>
> **The intended flow:** clone this repo, open it with your coding agent, and say
> *"install this app for me following INSTALL.md."* The agent does the scriptable parts
> and walks you through the few steps it can't do (macOS permission dialogs, a keychain
> click).

---

## What you're installing

**LocalWhisperFlow** — a fully-local macOS menu-bar dictation app (a Wispr Flow–style
"hold a key, speak, and cleaned-up text appears in whatever app is focused"), but 100%
on-device. Nothing leaves the Mac.

- **Speech-to-text:** whisper.cpp (`whisper-server`, runs on the GPU via Metal).
- **Cleanup:** a local LLM via Ollama (removes filler, fixes grammar, adapts tone).
- **Optional learning coach:** lessons/quiz/conversation, powered either by the local
  model or by Claude Opus through the user's own Claude Code subscription (never an API key).

---

## Agent: how to run this install

- Work through the phases **in order**. After each command, confirm it succeeded before continuing.
- A few steps are **GUI-only** and you cannot do them: granting Microphone + Accessibility
  permissions, creating the signing certificate, and clicking a keychain "Always Allow"
  prompt. When you reach one, **tell the user exactly what to click and wait** for them to
  confirm before moving on.
- Run a phase, report a one-line status, then continue. Don't dump large command output.
- If something fails, check **Troubleshooting** at the bottom before improvising.
- Downloads are large (~1.6 GB whisper model, ~5 GB Ollama model). Warn the user; let them run.

---

## Requirements

- **macOS 14 (Sonoma) or newer.** Apple Silicon (M-series) strongly recommended — whisper
  and the LLM run on the GPU.
- **~8 GB free disk** (whisper model + Ollama model).
- **Homebrew** and **Xcode Command Line Tools** (the Swift compiler).

---

## Phase 1 — Prerequisites

```bash
sw_vers                      # confirm ProductVersion >= 14
uname -m                     # arm64 = Apple Silicon (best); x86_64 works but is slower
command -v brew || /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
xcode-select -p || xcode-select --install   # GUI installer — tell the user to click "Install" and wait
swift --version              # must succeed before building
```

## Phase 2 — Local AI engines

```bash
# Speech-to-text engine (provides the `whisper-server` binary):
brew install whisper-cpp
command -v whisper-server

# Local LLM runtime:
brew install ollama
brew services start ollama          # or: ollama serve &   (the app also auto-starts it)

# Cleanup model (~5 GB — this is the default the app expects):
ollama pull gemma2:9b
# Faster / lighter alternative the user can pick later in Settings:
# ollama pull qwen2.5:7b
```

## Phase 3 — Whisper model

The app looks for the model in `~/Library/Application Support/LocalWhisperFlow/models/`.
Download the default (large-v3-turbo, ~1.6 GB — best for accented / non-native speech):

```bash
MODELS="$HOME/Library/Application Support/LocalWhisperFlow/models"
mkdir -p "$MODELS"
curl -L --fail -o "$MODELS/ggml-large-v3-turbo.bin" \
  https://huggingface.co/ggml-org/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
```

Lower-resource option: download `ggml-base.en.bin` the same way and select it in Settings.
(English-only models use the `.en` suffix; `large-v3-turbo` is multilingual, no suffix.)

## Phase 4 — (Optional) Claude-powered learning

The **dictation pipeline is always fully local.** The *learning* features (lessons, quiz,
conversation coach) can optionally use Claude Opus via the user's Claude Code subscription
instead of the local model — no API key is ever read or sent.

- If the user has Claude Code installed (`command -v claude`), it just works: set the lesson
  engine to **Claude** in Settings → the app calls `claude -p … --model opus` headlessly.
- If not, everything falls back to the local Ollama model. Skip this phase.

## Phase 5 — (Optional, advanced) Pronunciation scoring

The pronunciation-feedback feature uses a Python sidecar (PyTorch + a wav2vec2 phoneme
model) and `espeak-ng`. It's heavy and optional. Only set it up if the user asks; otherwise
skip — every other feature works without it. (`brew install espeak-ng` is the first step;
the app provisions its own Python env in Application Support on first use.)

## Phase 6 — Build the app

From the repo root (the folder you cloned):

```bash
./app/build-app.sh
```

This does a release build, assembles `LocalWhisperFlow.app`, and code-signs it.

**About code signing — recommended one-time setup.** The build signs with a self-signed
identity called **"LocalWhisperFlow Dev"** if it exists, otherwise it falls back to ad-hoc
signing. Ad-hoc is fine for a one-time install, but its identity changes on every rebuild,
so macOS makes you **re-grant Microphone/Accessibility after each update.** Creating the
named identity once avoids that.

To create it (GUI — **agent: you can't do this; walk the user through it**):
1. Open **Keychain Access**.
2. Menu **Keychain Access → Certificate Assistant → Create a Certificate…**
3. Name: `LocalWhisperFlow Dev` · Identity Type: **Self Signed Root** · Certificate Type:
   **Code Signing** → Create.
4. Verify: `security find-identity -p codesigning -v | grep "LocalWhisperFlow Dev"`
5. Re-run `./app/build-app.sh` so it signs with that identity.

Install to /Applications and launch (menu-bar app — no dock icon):

```bash
cp -R LocalWhisperFlow.app /Applications/
open /Applications/LocalWhisperFlow.app
```

## Phase 7 — Grant macOS permissions (user must do this)

After launch, a menu-bar icon appears (top-right). Two permissions are needed:

- **Microphone** — the first dictation prompts for it; click **Allow**. (Or preauthorize:
  System Settings → Privacy & Security → Microphone.)
- **Accessibility** *(required to paste into other apps)* — System Settings → Privacy &
  Security → **Accessibility** → enable **LocalWhisperFlow**. The app's menu has a
  "Grant Accessibility permission…" shortcut.

**Agent: you cannot toggle these. Tell the user precisely what to enable and wait for
confirmation before verifying.**

## Phase 8 — Verify it works

Headless end-to-end test (servers → STT → cleanup → history → coach), no GUI needed:

```bash
cd app
swift build
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav
```

Expected final line: **`ALL STAGES PASSED`**.

Then a real test: click the menu-bar icon → **Open Dashboard** to confirm it's running,
put the cursor in any text field, **hold Right Option**, say a sentence, release → the
text should appear.

---

## Using it (quick start)

- **Dictate:** hold **Right Option** (or Right Control), speak, release.
- **Command mode:** hold **Right Control + Shift**, speak an instruction that transforms
  the selected text ("make this more formal", "translate to English").
- **Dashboard** (menu bar → Open Dashboard): History · Learn · Lists · Settings.
- Full feature tour and keyboard map: see **README.md**.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `whisper-server not found` | `brew install whisper-cpp` |
| `Whisper model missing at …` | Phase 3 download didn't land in `~/Library/Application Support/LocalWhisperFlow/models/` |
| Ollama "connection refused" | `brew services start ollama` (or `ollama serve &`); ensure `ollama pull gemma2:9b` finished |
| Text isn't pasting into apps | Accessibility permission not enabled (Phase 7) |
| Permissions reset after an update | You used ad-hoc signing — create the "LocalWhisperFlow Dev" cert (Phase 6) and rebuild |
| `codesign` hangs / keychain prompt | A dialog is asking to use the signing key — click **Always Allow**. If you killed a codesign mid-run, delete any `*.cstemp` inside `LocalWhisperFlow.app/Contents/MacOS/` and re-run |
| First dictation is slow | The model is loading; later ones are fast (it's kept warm). |
| App doesn't appear | It's a menu-bar app (no dock icon) — look in the top-right menu bar. |

---

## For developers

Architecture, design specs, and the build history live in `README.md` and
`docs/superpowers/`. Build: `./app/build-app.sh`. Headless tests: the `*test` subcommands
(`selftest`, `speechtest`, `coursetest`, `typetest`, `cleanuptest`, `transformtest`, `nudgetest`, `convtest`, `liststest`,
`sm2test`, `learntest`, `quiztest`). Zero third-party Swift dependencies — pure SwiftUI +
AppKit, built with `swift build`, no Xcode project.
