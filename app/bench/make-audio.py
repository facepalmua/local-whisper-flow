#!/usr/bin/env python3
"""Make the benchmark clips: macOS voices reading known sentences, clean and with noise.

    python3 bench/make-audio.py /tmp/lwf-bench [set]

`set` (default 0) gives every sentence other voices and other noise, to check a change
on clips it was not tuned on.

Writes <name>.wav (16 kHz mono) and <name>.txt (what was said). Same input, same files:
the noise is seeded. No recording of a real person is used.
"""
import subprocess, sys, wave
from pathlib import Path
import numpy as np

RATE = 16000
EN = {  # name: text. No digits: "3" against "three" would count as a mistake.
    "e01": "Sounds good.",
    "e02": "Yes, let's do that.",
    "e03": "Can you call me back?",
    "e04": "Open the settings page.",
    "e05": "I will send it tomorrow morning.",
    "e06": "Please check the staging site before we launch it on Friday.",
    "e07": "The contact form does not send any emails, so nobody knows about the new leads.",
    "e08": "I think we should move the meeting to Thursday because the client is not ready.",
    "e09": "Can you look at the header on mobile? The menu button is hidden behind the logo.",
    "e10": "We changed the page title last week, and the number of clicks went up right away.",
    "e11": "Remove the old plugin first, then clear the cache and test the checkout page again.",
    "e12": "The backup finished without errors, but the images folder is much bigger than it was last month.",
    "e13": "Thanks for the quick answer. I will update the document and share the new version with the whole team this afternoon.",
    "e14": "When you open the report, look at the second table. It shows which pages lost traffic after the redesign, and why we want to bring some of them back.",
    "e15": "I tried to reproduce the problem on my laptop, but everything worked. It happens only when the user is logged out, so the cache is probably serving an old page to visitors.",
    "e16": "Here is what I suggest for the next sprint. We finish the search page, we fix the slow queries, and we write a short guide so that the support team can answer simple questions without asking a developer every time.",
    "e17": "Yesterday I spoke with the owner of the company. He is happy with the design, but he wants to change the photos on the home page. He will send new ones next week, and until then we should keep the old photos and continue with the other pages.",
    "e18": "The first thing I noticed is that the server answers slowly in the morning. I looked at the logs and found a job that starts at the same time every day and reads the whole database. If we move this job to the night, the site should be fast again when people start working.",
}
UK = {
    "u01": "Добре, дякую.",
    "u02": "Зателефонуй мені завтра вранці.",
    "u03": "Будь ласка, перевір сайт перед запуском у п'ятницю.",
    "u04": "Я надішлю тобі новий документ сьогодні ввечері, а ти подивись його завтра.",
    "u05": "Клієнт задоволений дизайном, але хоче змінити фотографії на головній сторінці.",
    "u06": "Вчора я довго шукав помилку і нарешті знайшов її. Сервер працює повільно, бо велика задача запускається щоранку. Ми перенесемо її на ніч.",
}
EN_VOICES = [("Samantha (Enhanced)", 185), ("Daniel (English (UK))", 200), ("Karen", 170), ("Rishi", 190), ("Moira", 180), ("Tessa", 215)]
UK_VOICES = [("Lesya (Ukrainian (Ukraine))", 170), ("Lesya (Ukrainian (Ukraine))", 215)]


def say(voice, rate, text, path):
    subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", str(path), f"--data-format=LEI16@{RATE}", text], check=True)
    with wave.open(str(path)) as w:
        a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float64) / 32768
    if a.size < RATE // 4:
        raise SystemExit(f"voice {voice!r} gave no sound; install it in System Settings > Accessibility > Spoken Content")
    return a


def rms(a):
    return float(np.sqrt(np.mean(a * a)))


def pink(n, rng):
    f = np.fft.rfft(rng.standard_normal(n))
    f /= np.sqrt(np.maximum(np.arange(f.size), 1))
    p = np.fft.irfft(f, n)
    return p / rms(p)


def save(path, a, text):
    a = np.clip(a, -1, 1)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes((a * 32767).astype("<i2").tobytes())
    path.with_suffix(".txt").write_text(text + "\n")


def main():
    out, other = Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 0; out.mkdir(parents=True, exist_ok=True)
    tmp = out / "_say.wav"
    talk = say("Fred", 190, " ".join(EN.values()), tmp)     # another person talking in the room
    talk /= rms(talk)
    for texts, voices, per in ((EN, EN_VOICES, 2), (UK, UK_VOICES, 2)):
        for i, (name, text) in enumerate(texts.items()):
            for k in range(per):
                voice, rate = voices[(i * per + k + 3 * other + other // 2) % len(voices)]
                rate += 12 * other
                v = say(voice, rate, text, tmp)
                v *= 0.06 / rms(v)
                rng = np.random.default_rng(1000 + i * 10 + k + 5000 * other)
                # A real recording starts and ends with a little room sound.
                a = np.concatenate([np.zeros(RATE * 3 // 10), v, np.zeros(RATE * 25 // 100)])
                n = a.size
                at = int(rng.integers(0, talk.size - n))
                for kind, noise in (("clean", 0.0005 * rng.standard_normal(n)),
                                    ("fan", 0.06 * 10 ** (-12 / 20) * pink(n, rng)),           # 12 dB below the voice
                                    ("talk", 0.06 * 10 ** (-15 / 20) * talk[at:at + n]),      # 15 dB below
                                    ("quiet", None)):
                    mix = a * 0.05 + 0.0002 * rng.standard_normal(n) if noise is None else a + noise   # far from the mic
                    save(out / f"{name}{'ab'[k]}-{kind}.wav", mix, text)
    tmp.unlink()
    print(f"{len(list(out.glob('*.wav')))} clips in {out}")


main()
