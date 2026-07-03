#!/usr/bin/env python3
"""
Pronunciation analyzer for LocalWhisperFlow.

    analyze_pronunciation.py <audio.wav> <transcript>

Pipeline (fully local):
  1. wav2vec2-xlsr-53-espeak-cv-ft recognizes the PHONEMES actually spoken.
  2. espeak-ng (via phonemizer) generates the EXPECTED phonemes per word
     from the transcript.
  3. Needleman-Wunsch-ish alignment (difflib) maps heard to expected;
     each word gets a 0-100 match score.

Prints JSON: {"overall": int, "words": [{word, expected, heard, score}]}
(words sorted worst-first; perfect words omitted from the list).
"""

import difflib
import json
import os
import sys
import wave

import numpy as np

# Function words are reduced in natural speech (schwa etc.) — comparing them to
# citation-form phonemes yields constant false positives. Skip them entirely.
FUNCTION_WORDS = {
    "a", "an", "the", "to", "of", "in", "on", "at", "for", "and", "or", "but",
    "is", "are", "was", "were", "be", "been", "am", "do", "does", "did", "had",
    "has", "have", "it", "its", "as", "by", "he", "she", "we", "i", "you",
    "they", "me", "him", "her", "us", "them", "my", "his", "our", "your",
    "that", "this", "with", "from", "so", "than", "then", "there", "would",
    "could", "should", "will", "can", "not", "no", "if",
}

os.environ.setdefault("PHONEMIZER_ESPEAK_LIBRARY", "/opt/homebrew/lib/libespeak-ng.dylib")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

MODEL = "facebook/wav2vec2-xlsr-53-espeak-cv-ft"


def fail(msg: str) -> None:
    print(json.dumps({"error": msg}))
    sys.exit(1)


def read_wav(path: str) -> np.ndarray:
    with wave.open(path, "rb") as w:
        if w.getframerate() != 16000 or w.getnchannels() != 1:
            fail(f"expected 16kHz mono wav, got {w.getframerate()}Hz/{w.getnchannels()}ch")
        pcm = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16)
    return pcm.astype(np.float32) / 32768.0


def main() -> None:
    if len(sys.argv) < 3:
        fail("usage: analyze_pronunciation.py <audio.wav> <transcript>")
    wav_path, transcript = sys.argv[1], sys.argv[2]

    import torch
    from phonemizer import phonemize
    from transformers import Wav2Vec2ForCTC, Wav2Vec2Processor

    audio = read_wav(wav_path)
    if len(audio) < 4000:
        fail("audio too short")

    processor = Wav2Vec2Processor.from_pretrained(MODEL)
    model = Wav2Vec2ForCTC.from_pretrained(MODEL)
    model.eval()

    with torch.no_grad():
        inputs = processor(audio, sampling_rate=16000, return_tensors="pt")
        logits = model(inputs.input_values).logits
    ids = torch.argmax(logits, dim=-1)
    heard = processor.batch_decode(ids)[0].split()  # list of phoneme tokens

    # Expected phonemes per word (espeak IPA, no stress marks for fair compare).
    words = [w.strip(".,!?;:\"'()") for w in transcript.split() if w.strip(".,!?;:\"'()")]
    if not words:
        fail("empty transcript")
    per_word = phonemize(
        words, language="en-us", backend="espeak", strip=True,
        with_stress=False, njobs=1,
    )
    expected_tokens: list[list[str]] = [list(p.replace(" ", "")) for p in per_word]
    heard_chars = list("".join(heard).replace(" ", ""))
    expected_chars: list[str] = [c for toks in expected_tokens for c in toks]

    # Global alignment; per-word score = matched chars in that word's slice.
    sm = difflib.SequenceMatcher(a=expected_chars, b=heard_chars, autojunk=False)
    matched = np.zeros(len(expected_chars), dtype=bool)
    for block in sm.get_matching_blocks():
        matched[block.a: block.a + block.size] = True

    results = []
    pos = 0
    for word, toks in zip(words, expected_tokens):
        n = len(toks)
        if n == 0:
            continue
        score = int(round(100 * matched[pos: pos + n].mean()))
        # Only content words are scoreable; short/function words reduce naturally.
        if word.lower() not in FUNCTION_WORDS and len(word) >= 3:
            results.append({
                "word": word,
                "expected": "".join(toks),
                "score": score,
            })
        pos += n

    overall = int(round(np.mean([r["score"] for r in results]))) if results else 0
    weak = sorted([r for r in results if r["score"] < 70], key=lambda r: r["score"])
    print(json.dumps({
        "overall": overall,
        "heard_phonemes": " ".join(heard)[:400],
        "words": weak[:8],
    }))


if __name__ == "__main__":
    main()
