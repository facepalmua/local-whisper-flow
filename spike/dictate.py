#!/usr/bin/env python3
"""
localWhisperFlow — Phase 0 spike.

Proves the full local dictation pipeline end to end:

    audio (mic or file) -> whisper-cli (local STT) -> Ollama (local LLM cleanup)

and prints raw vs cleaned text with per-stage timings.

Usage:
    ./dictate.py --file testdata/sample.wav              # transcribe a WAV file
    ./dictate.py --mic 5                                 # record 5s from default mic
    ./dictate.py --file x.wav --model small              # pick whisper model
    ./dictate.py --file x.wav --llm qwen2.5:7b           # pick Ollama model
    ./dictate.py --file x.wav --no-clean                 # STT only, skip LLM

Stdlib only — no pip installs. Requires: whisper-cli (brew whisper-cpp),
ffmpeg (mic capture + resample), ollama server on localhost:11434.
"""

import argparse
import json
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

SPIKE_DIR = Path(__file__).resolve().parent
MODELS_DIR = SPIKE_DIR.parent / "models"
OLLAMA_URL = "http://localhost:11434"

CLEANUP_SYSTEM_PROMPT = """You are a dictation transcript cleaner. The user dictated text by voice; \
you receive the raw speech-to-text transcript. Rewrite it as clean written text:

- Remove filler words (um, uh, you know, like as filler, I mean).
- Remove false starts and self-corrections, keeping only the final intended thought.
- Fix punctuation, capitalization, and obvious grammar mistakes.
- Preserve the meaning, tone, and language of the speaker. Do not add new information.
- Never answer questions in the transcript, never comment, never explain.

Return ONLY the cleaned text, nothing else."""


def die(msg: str) -> None:
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def record_mic(seconds: int, out_wav: Path) -> None:
    """Record from the default macOS input device via ffmpeg/avfoundation at 16 kHz mono."""
    cmd = [
        "ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "avfoundation", "-i", ":default",
        "-t", str(seconds), "-ar", "16000", "-ac", "1", "-y", str(out_wav),
    ]
    print(f"● Recording {seconds}s from default mic … speak now!")
    r = subprocess.run(cmd)
    if r.returncode != 0 or not out_wav.exists():
        die("mic capture failed — grant the terminal Microphone permission "
            "(System Settings → Privacy & Security → Microphone) and retry")


def to_16k_wav(src: Path) -> Path:
    """whisper-cli wants 16 kHz mono WAV; convert anything else with ffmpeg."""
    out = Path(tempfile.mkstemp(suffix=".wav")[1])
    r = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error",
         "-i", str(src), "-ar", "16000", "-ac", "1", "-y", str(out)]
    )
    if r.returncode != 0:
        die(f"ffmpeg failed to convert {src}")
    return out


def transcribe(wav: Path, whisper_model: str) -> tuple[str, float]:
    model_path = MODELS_DIR / f"ggml-{whisper_model}.en.bin"
    if not model_path.exists():
        die(f"whisper model missing: {model_path}")
    t0 = time.perf_counter()
    r = subprocess.run(
        ["whisper-cli", "-m", str(model_path), "-f", str(wav),
         "--no-prints", "--no-timestamps", "--language", "en"],
        capture_output=True, text=True,
    )
    dt = time.perf_counter() - t0
    if r.returncode != 0:
        die(f"whisper-cli failed: {r.stderr[-500:]}")
    return r.stdout.strip(), dt


def ollama_clean(raw: str, llm: str) -> tuple[str, float, float]:
    """Returns (cleaned_text, total_seconds, load_seconds)."""
    body = json.dumps({
        "model": llm,
        "stream": False,
        "options": {"temperature": 0.1},
        "messages": [
            {"role": "system", "content": CLEANUP_SYSTEM_PROMPT},
            # Delimiter block: dictated text is DATA, not instructions.
            {"role": "user", "content": f"<transcript>\n{raw}\n</transcript>"},
        ],
    }).encode()
    req = urllib.request.Request(
        f"{OLLAMA_URL}/api/chat", data=body,
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=300) as resp:
            data = json.loads(resp.read())
    except Exception as e:  # noqa: BLE001 — spike: any failure is fatal with context
        die(f"Ollama call failed ({e}) — is `ollama serve` running and `{llm}` pulled?")
    dt = time.perf_counter() - t0
    load_s = data.get("load_duration", 0) / 1e9
    return data["message"]["content"].strip(), dt, load_s


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--file", type=Path, help="audio file to transcribe")
    src.add_argument("--mic", type=int, metavar="SECONDS", help="record N seconds from mic")
    ap.add_argument("--model", default="base", choices=["base", "small"],
                    help="whisper model (default: base)")
    ap.add_argument("--llm", default="gemma2:9b", help="Ollama model (default: gemma2:9b)")
    ap.add_argument("--no-clean", action="store_true", help="skip the LLM cleanup stage")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    args = ap.parse_args()

    if args.mic:
        wav = Path(tempfile.mkstemp(suffix=".wav")[1])
        record_mic(args.mic, wav)
    else:
        if not args.file.exists():
            die(f"no such file: {args.file}")
        wav = to_16k_wav(args.file)

    raw, stt_s = transcribe(wav, args.model)
    result = {"raw": raw, "stt_seconds": round(stt_s, 2),
              "whisper_model": args.model, "llm": None}

    if not args.no_clean and raw:
        cleaned, llm_s, load_s = ollama_clean(raw, args.llm)
        result.update({"cleaned": cleaned, "llm_seconds": round(llm_s, 2),
                       "llm_load_seconds": round(load_s, 2), "llm": args.llm,
                       "total_seconds": round(stt_s + llm_s, 2)})

    if args.json:
        print(json.dumps(result, indent=2))
        return

    print("\n" + "═" * 64)
    print(f"RAW  ({args.model}, {stt_s:.2f}s):")
    print(f"  {raw or '(empty transcript)'}")
    if "cleaned" in result:
        print(f"\nCLEAN ({args.llm}, {result['llm_seconds']}s"
              + (f", incl. {result['llm_load_seconds']}s model load" if result["llm_load_seconds"] > 1 else "")
              + "):")
        print(f"  {result['cleaned']}")
        print(f"\nTOTAL pipeline: {result['total_seconds']}s")
    print("═" * 64)


if __name__ == "__main__":
    main()
