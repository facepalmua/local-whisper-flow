# LocalWhisperFlow — agent guide

This repository is **LocalWhisperFlow**, a fully-local macOS menu-bar dictation app
(hold a hotkey, speak, and cleaned-up text is inserted into whatever app is focused —
speech-to-text via whisper.cpp, cleanup via a local Ollama model, all on-device).

## If the user wants to install or run it

Follow **[INSTALL.md](INSTALL.md)** step by step — it is an installation playbook written
for you (an AI coding agent). You will: install Homebrew dependencies (`whisper-cpp`,
`ollama`), download the whisper model, pull an Ollama model, build the app with
`./app/build-app.sh`, and guide the user through the macOS steps you can't do yourself.

**Be honest about what you can't do.** Granting Microphone/Accessibility permissions,
creating the code-signing certificate in Keychain Access, and clicking the keychain
"Always Allow" prompt are GUI-only — tell the user exactly what to click and wait for them
to confirm. Verify each phase (e.g. run the `selftest` subcommand at the end).

## If the user wants to develop it

See **README.md** for the architecture and feature tour, and **`docs/superpowers/`** for
the design specs and implementation plans. Build with `./app/build-app.sh`; run the
headless `*test` subcommands (listed in README → Testing) to verify changes. The project
is pure SwiftUI + AppKit with zero third-party Swift dependencies (built via `swift build`,
no Xcode project). Requirements: macOS 14+, Homebrew, Xcode Command Line Tools, Ollama,
whisper.cpp.
```
