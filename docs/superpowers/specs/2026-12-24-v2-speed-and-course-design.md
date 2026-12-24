# v0.2: faster dictation, live typing, names, and a course

## Why
After speaking, users waited for speech-to-text plus cleanup of the whole recording
(about 6 s for 10-20 s of speech, 17 s for 1-2 minutes). Names were misheard, and the Learn tab was a long
list with no clear next step.

## Decisions
| Area | Choice | Why, and what was rejected |
|---|---|---|
| Speed | `SpeechSegmenter` cuts at pauses; `DictationSession` transcribes and cleans phrases while the user speaks | Quantized models were slower on M1 Pro; shrinking `audio_ctx` returned garbage |
| Budget | Balanced mode waits at most 1.5 s for the cleanup model after speech-to-text ends, then uses `QuickPolish` | An unbounded wait was the main complaint |
| Sentences | A phrase's last full stop is held back until the next phrase shows whether the sentence goes on | Cutting at pauses otherwise produces "the audit. To be run" |
| Live words (0.2.1) | `LiveDictation` transcribes the open phrase again about every 0.8 s; a word is typed once two passes agree or two words follow it. After release one correction (backspace + retype) turns it into the cleaned text, only if the cursor wasn't touched | Typing whole cleaned phrases showed nothing in dictations under ~6 s |
| Private lessons | `my-mistakes.json` in App Support, same format as the course | The user's own sentences must stay out of this public repo |
| Correction (0.2.2) | The last words are typed right after speech-to-text; the cleanup then gets up to 5 s, starts in the pause before the release, and stops when the user types, clicks or dictates again | gemma2 needs 2.0–2.6 s, so the 1.5 s limit threw away every result. A shorter prompt saved 0.3 s but changed the meaning more often |
| Live typing | Unicode key events with cleared modifiers; paste when there are line breaks; stops if the front app changes | Typed Return would send chat messages |
| Names | Whisper prompt as a sentence, then aliases, neighbour rules and a sound key (`Glossary`) | A plain word list barely influenced whisper |
| Cleanup model | gemma2:9b stays default | qwen2.5:7b is about 2x faster but changed the meaning in 2 of 8 test clips |
| Course | 8 units x 4 lessons from `app/tools/build-course.py`; marking is deterministic | An LLM marker is slow and inconsistent |
| Motivation | XP, streak, daily goal, retry of missed items | No hearts: punishment makes people stop |
| Privacy | `plan.json` and `glossary.json` live in Application Support only | This repo is public |

## Data
New tables in `history.sqlite`: `course_progress`, `xp_log`, `talk_log`; new column `history.wait_seconds`.
Existing tables and ports are unchanged.
