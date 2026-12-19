# Skydive Companion (local macOS prototype)

A small floating text box that Skydive can **type its reply into**. Text appears immediately,
with readable Markdown-style formatting, and the companion **starts speaking stable sentence or
phrase chunks while the reply is still being typed**, in order, without repeating text when
earlier text is edited.

It does **not** read Skydive's transcript, screen (OCR), network traffic or private files.
The only handoff is: Skydive focuses a box and types into it like a keyboard.

_Status: prototype, 19 Dec 2026. Measured results are in "What was tested" below._

---

## Launch

```bash
open "$HOME/Documents/Skydive/SkydiveCompanion/build/Skydive Companion.app"
```

Rebuild (local Swift toolchain only, no packages downloaded):

```bash
cd ~/Documents/Skydive/SkydiveCompanion && ./scripts/build.sh
```

Re-run the tests: logic checks, the headless text-layout check (nothing appears on screen), then the
end-to-end self-test at low volume. The self-test opens two small boxes at the top-right for about two
minutes and types sample text into them.

```bash
cd ~/Documents/Skydive/SkydiveCompanion && .build/release/CompanionChecks
```

```bash
~/Documents/Skydive/SkydiveCompanion/scripts/layoutcheck.sh
```

```bash
cd ~/Documents/Skydive/SkydiveCompanion && "build/Skydive Companion.app/Contents/MacOS/SkydiveCompanion" --selftest all --volume 0.05 --log /tmp/skydive-events.jsonl --report /tmp/skydive-report.json
```

## How Skydive should use it

1. Click inside a box (or activate "Skydive Companion" and the last-used box takes the typing).
2. Type the reply. Markdown is fine (`#` headings, `-` bullets, `**bold**`, `` `code` ``, fenced code, links).
3. Optional: press **⌘↩** at the end to speak the last bit immediately instead of waiting ~0.5 s.
4. For a new reply: **⌘K** (Clear Box), or ⌘A then Delete, then type.

## Controls

Each box has a header with a status dot, a status line (when idle it names the voices in use, e.g.
"Idle · EN Samantha · PT Faber") and buttons:

| Button | Shortcut | What it does |
|---|---|---|
| Waveform + **Auto / EN / PT** | | **Voice & language** for this box: language (Auto-detect, English only, Português only), the English voice model and voice (Kokoro neural or any installed macOS voice), the Portuguese voice, speed, and "Hear sample" buttons. |
| ■ Stop | ⌘. | Stops speech now and **skips the rest of this reply**. Speech resumes automatically for a new reply (box cleared, or typing resumes after a ≥3 s pause), or press ▶ (same button) to resume. Skipped text is never replayed. |
| Speaker: Mute (box) | ⇧⌘M | Text keeps appearing, nothing from this box is spoken. Unmute does not replay. |
| ⏸ Pause / ▶ Resume | ⇧⌘P | Pauses speech mid-word; resume continues the same sentence, then the queue. |
| Eraser | ⌘K | Clears the box and stops its speech. |
| Compact | ⇧⌘C | Shrinks the box to a one-line strip showing the sentence being spoken. |
| ⋯ | | Rename, opacity, move to a corner, text size, Voice & Language, chunking options, close. |

App-wide: **Stop all ⌥⌘.**, **Mute all ⌥⇧⌘M**, New box ⌘N, bigger/smaller text ⌘= / ⌘-.

Global shortcuts (work while another app is in front; Carbon hot keys, no Accessibility permission):
**⌃⌥⌘.** stop all · **⌃⌥⌘M** mute all · **⌃⌥⌘P** pause/resume · **⌃⌥⌘B** show/hide all boxes.
There is also a menu-bar icon (speech bubble) with the same actions and the Voice & Language menu.

Text: 18 pt by default (was 15 pt), ⌘= / ⌘- to change, ⌘0 for the default. Long lines always wrap at
the box's current width; the box never scrolls sideways, and a cleared box starts again at the top-left.

Getting it out of the way: boxes float above other apps by default (View → Keep Boxes on Top),
can be moved by the title bar or header, resized from any edge, made compact, set to 50–85 %
opacity, snapped to a screen corner, shown on all Spaces, or hidden with ⌃⌥⌘B.
Box positions are remembered. Box text is **not** saved anywhere.

## Speech rules (what gets spoken, and when)

- A chunk is committed when it is stable: a sentence end (`.` `!` `?` `…` followed by a space or
  newline; abbreviations like "Dr." "e.g." "Sr." and decimals like 3.14 don't split), or the end of a line
  (headings, bullets).
- **Fast start:** if nothing is being spoken, a long first sentence may start at a comma/colon/dash once
  it has ≥24 characters.
- **Long runs:** while speech is busy, a run without a sentence end is split at its last comma after
  140 characters (at a word after 240).
- **Typing pauses:** a pending sentence that ends in punctuation is spoken after 0.45 s; mid-sentence,
  whole words are spoken after 1.4 s (can be turned off: Speech → "Speak Partial Phrases During Typing
  Pauses"); everything pending is spoken after 2.6 s (end of a reply with no final punctuation).
- **One ordered queue** for all boxes (one voice at a time, in commit order).
- **Edits:** text already handed off is never committed again, so fixing a typo in an earlier sentence
  does not repeat it. If the edit touches a chunk that is queued but not yet audible, that chunk is
  cancelled and re-chunked, so the corrected version is spoken. Audio already heard can't be taken
  back: if heard text is deleted and retyped, only the replacement text is spoken (e.g. "42." → "43."
  speaks "43."). Deleting the sentence being spoken stops it.
- Markdown markers, fenced code blocks and URLs are not read aloud (a bare URL is read as
  "a link to example.com").
- Language (per box, from the waveform button): Auto-detect English/Português (on-device
  NaturalLanguage, per chunk; short chunks follow the previous chunk unless they contain
  Portuguese-only letters), English only, or Português only. New boxes start with the last choice.

Timings are adjustable with `defaults write local.skydive.companion idlePunctuation -float 0.45`
(also `idlePhrase`, `idleFinal`, `replyGap`).

## Voices and engines

Everything is on-device. Nothing is downloaded or installed. Choose in the box's waveform button,
the ⋯ menu, Speech menu or menu-bar icon → Voice & Language. Choices are saved
(`defaults read local.skydive.companion`).

| Voice model | Language | Voices available to the app on this Mac | Notes |
|---|---|---|---|
| **macOS voices** (AVSpeechSynthesizer), default | English and Portuguese | Portuguese: **Faber** (Piper add-on, pt-BR) is picked first. English: only standard voices were visible to the app in the last run (**Samantha** picked first; also Daniel, Karen, Moira, Tessa, Rishi, Fred, Eloquence voices). | Starts in about 10–60 ms. |
| **Kokoro · af_heart** (neural), opt-in | English only | af_heart, the only Kokoro voice in the local cache; the menu lists whatever Kokoro voices are already cached | Clearly less robotic than Samantha. Runs the existing venv at `~/Documents/Skydive/kokoro-tts-test` offline (`HF_HUB_OFFLINE=1`). Portuguese still uses Faber. Choosing it shows a one-time explanation. |
| macOS legacy (NSSpeechSynthesizer) | Fallback only | System voice for the language | Used only if the chosen engine fails to start a chunk within 3 s. |

Choosing a macOS English voice turns Kokoro off; with Kokoro on, the macOS English voice is shown
with a dash: it is the fallback while Kokoro starts or if it fails.

**About "Voice 4" (Siri, en-US):** a command-line probe on this Mac listed it, but the app can't use
it. Inside the app `speechVoices()` returns 181 voices without it, and asking for it by identifier
also returns nothing (checked in the app, 19 Dec 2026). The best English macOS voice the app gets is
Samantha, so **Kokoro af_heart is the less robotic English option**.
Better macOS English voices (e.g. "Premium" voices) could be added in System Settings → Accessibility →
Spoken Content. That is a download and was not done.

Fallback order per chunk: Kokoro (if on, English, ready) → macOS voice → legacy voice.
A chunk is never re-spoken on another engine once any of it was heard.

### Latency tradeoffs

Measured on this Mac, 19 Dec 2026. "t0" = the key that completes a chunk, "t1" = engine reports
audio started (`didStart`). This is not a microphone measurement.

| What | macOS voice (in the app) | Kokoro af_heart (in the app) |
|---|---|---|
| Sentence end typed → speech starts (t1 − t0) | 34–61 ms after the `.`; 2–18 ms after the following space (6 runs) | 354–387 ms after the `.` (2 runs) |
| First speech while the reply is still being typed | started 1.87–1.92 s before the last key | started 1.55–1.58 s before the last key |
| Last sentence handed to the voice after the last key | ~0.54–0.56 s | ~0.54 s, plus ~0.3 s synthesis |
| Synthesis per sentence | n/a | 301–333 ms for 1.8–2.2 s of audio. In a script: 0.20 s ("Done.") to 0.76 s (long sentence) |
| Engine start | immediate | 7.9 s; the macOS voice speaks until it's ready |
| Real-time factor | n/a | 0.13–0.18 (synthesis time ÷ audio length) |

Tradeoff: macOS voices are instant but the English ones available to the app sound robotic.
Kokoro sounds much more natural, but costs a cold start and about 0.2–0.8 s per sentence. The next
sentence is synthesized while the current one plays, so the gap shows mostly on the first sentence. If a
Kokoro chunk isn't ready within 3 s, that chunk uses the macOS voice instead.

## What was tested

**End-to-end self-test in the real app, current build: 51 passed, 0 failed** (19 Dec 2026, volume
0.05; macOS voices first, then Kokoro in the same process). Input is real `keyDown` events sent
straight to the box's window, so they never go through keyboard focus. Every check compares the exact
text spoken.

- Streaming, 3 runs: speech in order; each sentence started before the next was typed; every typed
  character visible right away (0 misses).
- Pause mid-sentence: a fast clause start at the comma, every word spoken once.
- Edit a queued sentence: the typo was never spoken, and the corrected text was spoken in its place.
- Edit text already heard: no repeat; "42." → "43." spoke only "43.".
- Stop (⌘.): speech stopped 12 ms after the key; the rest of the reply was skipped; the next reply
  after a pause was spoken.
- Mute box, Mute all, Pause/Resume: nothing advanced or repeated.
- Clear: stopped 2 ms after the delete key, and old text never resumed.
- Two boxes: one ordered queue; clearing box 1 kept box 2; closing a box stopped its speech in 1 ms.
- Markdown: markers, code and URL not spoken; bold, heading and monospaced code styled.
- Portuguese: routing en → pt → pt, spoken with Faber.
- Layout:
  - text is 18 pt;
  - a long line with a URL wraps inside the box at 420, 360, 640 and 420 pt wide, with no sideways
    scroll;
  - Clear returns to the top-left, and the next reply starts fully visible.
- Voice & Language:
  - the header button is present;
  - the menu lists Kokoro af_heart, 26 English and 11 Portuguese macOS voices, with Faber first;
  - "Português only" routes the box to Portuguese and the button shows PT; back to Auto works;
  - both "Hear sample" items play (Samantha, Faber).
- Kokoro: the helper started offline in 7.9 s; English was spoken by Kokoro, Portuguese fell back to
  Faber, and no chunk failed over.

The first build's run (before the layout and voice changes) also passed 31/31. That run didn't check
layout, which is how the wrapping bug got through.

Also: logic checks (`CompanionChecks`) 37/37, and the headless text-layout check
(`scripts/layoutcheck.sh`) 23/23. In the old setup the layout check found the text view 840 pt wide in
a 420 pt box.

## Known limitations

- **Real Skydive typing was not tested.** The tests send real keyDown events to the box
  themselves; how Skydive focuses the box and types (speed, key events vs. paste, focus changes) is
  still to be tried.
- The box must have keyboard focus to receive text. If another box or app takes focus, typing goes
  there.
- Heard audio can't be undone. Edits to text already spoken only speak the replacement.
- Language is guessed per chunk. A single sentence that mixes English and Portuguese is read in one
  voice.
- One queue for all boxes: replies typed into two boxes at the same time are spoken interleaved in
  commit order, not box by box.
- English macOS voices visible to the app are standard (robotic) ones; "Voice 4" isn't available to
  the app. Kokoro is English only, needs ~8 s to start, and is launched from a folder in Documents,
  so macOS may ask once for Documents access when the app is opened normally.
- Kokoro offers only voices already cached (af_heart). Other Kokoro voices, including its Portuguese
  ones, would need a download.
- Global shortcuts (⌃⌥⌘ …) are registered but were not exercised by the self-test.
- Latency is engine-reported (`didStart`), not measured acoustically; tests ran at volume 0.05.
- No app icon yet: Finder and the Dock show the generic macOS app icon.
- Ad-hoc signed local build; not notarized.

## Project layout

- `Sources/CompanionCore/` chunking (`TextChunker`), per-box edit tracking (`ReplyTracker`), the shared
  queue and engine protocol (`SpeechQueue`), speech text cleanup and language guess (`SpeechText`), event log.
- `Sources/SkydiveCompanion/` the AppKit app: boxes (`BoxController`), the wrapping text area
  (`TextArea`), live Markdown styling,
  engines (`Engines.swift`), voice selection, menus and global shortcuts (`AppDelegate`), the self-test.
- `Sources/CompanionChecks/` deterministic logic checks with a fake engine and clock.
- `Tests/LayoutCheck/` headless text-area check, run by `scripts/layoutcheck.sh`.
- `Resources/kokoro_helper.py` the Kokoro bridge (JSON lines over stdin/stdout).
- `scripts/build.sh` builds `build/Skydive Companion.app`.
