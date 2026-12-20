# Companion reference and test history

[Back to the README](../README.md)

These notes cover several builds, including tests on 19 December 2026. References to the current build,
installed voices, timings and paths describe the machine and run in each entry.
Later checks supersede earlier open questions. See the README for the latest summary.

## Controls

Each box has one header row (44 pt). From left to right:

| Control | Shortcut | What it does |
|---|---|---|
| ✕ Close | ⌘W | Closes the box (its speech stops). |
| Status capsule | | Dark "ink" capsule with a colored dot: Idle (names the voices, e.g. "EN Kokoro af_heart · PT Faber"), Typing…, Queued, Speaking · *voice*, Paused, Stopped, Muted, Kokoro loading…, Note · *time*. |
| Waveform + **Auto / EN / PT** | | **Voice & language** for this box: language (Auto-detect, English only, Português only), the English voice model and voice (Kokoro neural or any installed macOS voice), the Portuguese voice, speed, and "Hear sample" buttons. Below 460 pt wide it shows only the icon. |
| ⏸ Pause / ▶ Resume | ⇧⌘P | Pauses speech mid-word; resume continues the same sentence, then the queue. |
| ■ Stop | ⌘. | Stops speech now and **skips the rest of this reply** (turns red while speech is active). Speech resumes automatically for a new reply, or press ▶ (same button). Skipped text is never replayed. |
| Speaker: Mute (box) | ⇧⌘M | Text keeps appearing, nothing from this box is spoken. Unmute does not replay. |
| ✎ **New Reply** | ⌘K | Stops this box's speech, keeps its text in **Earlier Replies**, and empties the box. The keyboard focus stays in the box. |
| 📌 **Keep as Note** | ⇧⌘K | Moves the text to a **note**: a muted copy of the box, placed slightly behind and below it. The box empties, keeps the focus, and is ready for the next reply. |
| ⋯ Options | | New Reply, Keep as Note, Earlier Replies, automatic new reply, Return to Previous App, rename, layout (opacity, corner, compact), text size, Voice & Language, close. |

Every header button is a 30 × 30 pt target with a 16 pt SF Symbol (was 24 × 22 pt with 13 pt
symbols), shows a hover background, has a tooltip that names its shortcut, and acts on the **first
click** even while another app is in front. Drag the header to move the box; **double-click it to make
the box compact** (a one-line strip with the sentence being spoken).

**Notes and Earlier Replies.** Notes have only ✕, the capsule ("Note · 14:32") and ⋯. They are never
spoken. ⋯ → Earlier Replies lists the last 30 replies from any box, newest first; choosing one
opens it as a note **in front** of the box, so it can be read (Keep as Note puts its note **behind**). **Close All Notes** is in ⋯, the Window menu and the menu-bar icon. Earlier
Replies are kept in memory only: they are never written to disk and are gone when the app quits.

**Automatic new reply (opt-in, off by default).** ⋯ → "Start New Reply When Typing Resumes After" →
5 s / 10 s / 30 s / 1 min. When typing resumes at the end of the box after that much quiet, the box
first does New Reply by itself. It does nothing while you edit in the middle of the text, select
text, or compose accents. It is off by default because a pause inside a long reply would
otherwise split it.

**Focus.** "Finish Reply and Return to *App*" (⌥⌘↩ with the Return key or the keypad Enter key; also in
⋯ and the Speech menu) speaks whatever is pending and gives the keyboard back to the app that was in
front before the box. It is deliberately a command, not automatic: returning on a pause could send the
rest of a reply into the other app.

- It uses macOS 14+ cooperative activation: the companion yields activation to that app, then asks
  macOS to activate it.
- If macOS declines, or the companion is still in front half a second later, the status capsule says
  so ("Couldn't return to Finder", "Still here: macOS didn't switch to Finder") instead of failing
  silently.

**Diagnostics (opt-in).** Speech → "Record Diagnostic Log (no reply text)" writes timings and states
for this session to `~/Library/Logs/SkydiveCompanion/diagnostics-*.jsonl`. Reply text is replaced by its
length. The log covers:

- what was spoken, when, and by which voice;
- where the highlight was drawn;
- the focus-return outcome and the app in front afterwards.

Turn it off from the same menu item. Nothing is recorded unless it is on.

App-wide: **Stop all ⌥⌘.**, **Mute all ⌥⇧⌘M**, New box ⌘N, bigger/smaller text ⌘= / ⌘-.

Global shortcuts (work while another app is in front; Carbon hot keys, no Accessibility permission):
**⌃⌥⌘.** stop all · **⌃⌥⌘M** mute all · **⌃⌥⌘P** pause/resume · **⌃⌥⌘B** show/hide all boxes.
There is also a menu-bar icon (speech bubble) with the same actions, Voice & Language, Earlier Replies
and Close All Notes.

Text: 18 pt by default (was 15 pt), ⌘= / ⌘- to change, ⌘0 for the default. Long lines always wrap at
the box's current width; the box never scrolls sideways, and an emptied box starts again at the top-left.
The sentence being spoken has a soft accent-colored rounded highlight.

Getting it out of the way: boxes float above other apps by default (View → Keep Boxes on Top),
can be moved by the header, resized from any edge, made compact, set to 50–85 % opacity, snapped to a
screen corner, shown on all Spaces, or hidden with ⌃⌥⌘B. Box positions are remembered. Box text is
**not** saved anywhere.

### Look and feel (design tokens in `Theme.swift`)

- Apple-like: system translucent material (popover), SF Pro text, SF Symbols (medium weight),
  semantic colors, so light and dark mode follow the system. No title bar: the header *is* the window
  top, with no traffic-light buttons, and the window keeps the system's rounded corners and shadow.
- Skydive cue: the status sits in a dark **"ink" capsule**, echoing the dark marker labels Skydive
  draws on screen. **Provisional:** Skydive's exact colors and typography weren't checked (no
  Skydive app or screenshot was used), so the accent is the user's system accent and the ink is a
  neutral near-black (light mode) or translucent light gray (dark mode). Swap the two tokens to match
  Skydive once its palette is known.
- Status colors: gray idle/typing, blue queued, green speaking, yellow paused, orange stopped, red
  muted, purple Kokoro loading, teal note.
- The build generates a Companion icon for Finder and the Dock.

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
- **Pause, then a new reply: the new reply wins.** Pause is app-wide. If a new reply starts while
  paused, the older reply's pending audio is dropped, including the paused sentence; its text and box
  stay for reading. A new reply means:
  - text arriving in another box;
  - the same box after New Reply or Clear;
  - or typing that resumes in the same box after a pause of 3 s or more.

  The new reply stays paused until you press Resume. More text of the *same* reply arriving while
  paused is kept. Without a pause, boxes keep their commit order.
  A fenced code block with letters in another box can supersede paused audio
  even if the block itself produces no speech.
- **Edits:** text already handed off is never committed again, so fixing a typo in an earlier sentence
  does not repeat it. If the edit touches a chunk that is queued but not yet audible, that chunk is
  cancelled and re-chunked, so the corrected version is spoken. Audio already heard can't be taken
  back: if heard text is deleted and retyped, only the replacement text is spoken (e.g. "42." → "43."
  speaks "43."). Deleting the sentence being spoken stops it.
- Markdown markers, fenced code blocks and URLs are not read aloud (a bare URL is read as
  "a link to example.com").
- Language (per box, from the waveform button): Auto-detect English/Português, English only, or
  Português only. New boxes start with the last choice. Auto-detect, per chunk, on-device:
  1. 12+ letters: NaturalLanguage, if it is at least 70 % sure;
  2. shorter chunks: Portuguese-only letters (ã, õ, ç, á, ê…) mean Portuguese;
  3. then common words: "Sim", "Não", "Obrigado", "Claro", "Bom"… are Portuguese; "Yes", "Thanks",
     "Done", "Sure"… are English; words both languages use ("Ok", "No", "A"…) don't count;
  4. then the text typed right after the chunk, if any is there yet;
  5. otherwise the previous chunk's language, carried over from the previous reply.

  So "Sim." before Portuguese is Portuguese even after an English reply. An ambiguous "Ok." that
  opens a reply follows the last language, because the next words usually aren't typed yet.
- **One voice per reply:** the first chunk of each language fixes the engine for the rest of that
  reply. If Kokoro finishes loading mid-reply, that reply stays on the macOS voice, and Kokoro starts
  with the next one; the status says "Kokoro from the next reply". A new reply starts after New
  Reply, or when typing resumes after a pause of 3 s or more with nothing left to say.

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

While Kokoro loads (about 8 s), the capsule and the voice summary say **"Kokoro loading… Samantha until
ready"** and the voice button turns purple. A chunk spoken by the fallback shows "Speaking · Samantha
· Kokoro loading" (or "· Kokoro unavailable"). "Hear English Sample" now **waits for Kokoro** instead
of playing in Samantha first (that switch was seen in the first real use).

**About "Voice 4" (Siri, en-US):** a command-line probe on this Mac listed it, but the app can't use
it. Inside the app `speechVoices()` returns 181 voices without it, and asking for it by identifier
also returns nothing (checked in the app, 19 Dec 2026). The best English macOS voice the app gets is
Samantha, so **Kokoro af_heart is the less robotic English option**.
Better macOS English voices (e.g. "Premium" voices) could be added in System Settings → Accessibility →
Spoken Content. That is a download and was not done.

**How Faber is produced** (checked on this Mac, 19 Dec 2026):

- The companion's "macOS" engine is `AVSpeechSynthesizer`. Each Portuguese chunk becomes an
  `AVSpeechUtterance` using the installed Faber voice.
- macOS lists that voice because **Piper** (version 1.0.19)
  installs an Audio Unit extension, `PiperTTS.appex`. Its type is `ausp`, a speech-synthesizer audio
  unit, and it is registered with the system.
- macOS runs that extension to make the audio. The companion only picks the voice and receives
  start/finish events for each sentence. In the self-test, "Olá, amigo." took 1.7 s and the next
  sentence 2.4 s.
- Faber is picked first because the voice ranking prefers non-Apple (add-on) pt-BR voices. The other
  Portuguese voices here are Apple's Luciana (compact), the Eloquence voices and Joana (pt-PT).
- Kokoro never speaks Portuguese in this setup.

Fallback order per chunk: Kokoro (if on, English, ready) → macOS voice → legacy voice.
A chunk is never re-spoken on another engine once any of it was heard.

### Latency tradeoffs

Measured on this Mac, 19 Dec 2026. "t0" = the key that completes a chunk, "t1" = engine reports
audio started (`didStart`). This is not a microphone measurement.

| What | macOS voice (in the app) | Kokoro af_heart (in the app) |
|---|---|---|
| Sentence end typed → speech starts (t1 − t0) | 34–61 ms after the `.`; 2–18 ms after the following space (9 runs) | 310–387 ms after the `.` (4 runs) |
| First speech while the reply is still being typed | started 1.87–1.92 s before the last key | started 1.55–1.58 s before the last key |
| Last sentence handed to the voice after the last key | ~0.54–0.56 s | ~0.54 s, plus ~0.3 s synthesis |
| Synthesis per sentence | n/a | 301–333 ms for 1.8–2.2 s of audio. In a script: 0.20 s ("Done.") to 0.76 s (long sentence) |
| Engine start | immediate | 7.9–11.7 s (2 runs); the macOS voice speaks until it's ready |
| Real-time factor | n/a | 0.13–0.18 (synthesis time ÷ audio length) |

Tradeoff: macOS voices are instant but the English ones available to the app sound robotic.
Kokoro sounds much more natural, but costs a cold start and about 0.2–0.8 s per sentence. The next
sentence is synthesized while the current one plays, so the gap shows mostly on the first sentence. If a
Kokoro chunk isn't ready within 3 s, that chunk uses the macOS voice instead.

## What was tested

### Local changes since the integrated run

**188/188 headless checks** (106 logic, 55 offscreen layout, 27 menu and test checks).
The previous headless snapshot was 164/164 (96, 48, 20). Speech and focus activation
are simulated. These are local runs, not CI.

- Before the fixes, retiring a simulated engine while it spoke A started prepared B
  on the retiring engine and left C waiting. Muted fragments replayed after unmute
  in all four combinations of per-box/global mute and paused/running playback.
  After the fixes B and C drained on the replacement engine and muted text stayed
  visible without replay. New speech still worked.
- The pause test now checks both waits and matching playback events through both
  finishes. The old interrupted sequence would fail the new check.
- Note placement now accounts for the screen's visible area after the cascade offset.
  Geometry checks cover compact and expanded boxes near the lower-left edge.

### Follow-up QA

A separate release build passed 81/81 assertions across 19 scenarios. Both
sentences finished in the stricter pause test. Manual checks covered switching
voices with prepared audio, mute, pinning near the screen edge and stopping
a waiting Kokoro sample. Switching voices interrupted the current item.
Pinned notes remained on screen but could overlap. Playback was checked
through engine events, without acoustic recording.

### Integrated QA before those changes

**81/81 assertions across 19 scenarios** in a separate QA build. Both corrected-edit
sentences started with Kokoro. The pause scenario needs qualification. Skydive clicked
Pause in the QA box around 02:40:30 UTC. An extra pause was logged during the second
sentence, the idle wait expired and the reset cancelled playback. The old check only
compared starts for playback order. Completion was inconclusive in that run.

**9/9 in a separate run** (7 Kokoro startup and 2 pause checks). Both sentences
finished in order with a single pause and resume and no cancellation. The pin was
also checked manually in expanded and compact boxes. After moving the original
box, both notes were readable and neither generated speech events. Playback evidence
comes from engine events, without an independent acoustic recording.

### Earlier results

**Full in-app self-test before the queued-edit timing fix (19 Dec 2026, volume 0.05): 79 passed, 1 failed.**

- Highlight: passed in English (Kokoro af_heart, the saved choice) and in Portuguese (Faber), y 12 → 42 → 72,
  then cleared.
- `pausenew`: passed 3/3. The old reply's audio was dropped, its text stayed, and only the new reply
  was spoken after Resume.
- Kokoro loaded in 8.5 s. Speech started 318–320 ms after the period. 0 missed keystrokes out of 2,696.
- The failure was a timing assumption in `edit-queued`. In run5, Kokoro received item 11 at
  34.033 s. The queued typo (12) was cancelled at 34.423 s. Synthesis took 668 ms and the
  engine reported start at 34.725 s, 302 ms after cancellation. Until start, the tracker counts
  both the synthesizing and pending items as queued. Only 11 and corrected item 13 started.
- **Revised scenario run alone (`edit-queued`): 3/3 passed, but with the macOS voice (Samantha),
  not Kokoro.** Kokoro was still loading when the scenario began, so the chosen engine fell back for
  both sentences. The typo was cancelled 0.4 s after the first sentence started. For the next run, the
  scenario was changed to wait up to 30 s for Kokoro to finish loading and report
  which voices spoke. The exact-text checks passed. The following Kokoro run used the revised scenario.
  Timing (0.4 s between start and correction) may have shifted with system load. The check doesn't
  depend on an exact delay, only on the order of events.
- **With Kokoro (run alone, authorized, 19 Dec 2026, `build-test/`, volume 0.05): 3/3 passed. Only
  Kokoro af_heart spoke.**
  - Kokoro loaded in 8.3 s, and the scenario waited for it.
  - First sentence: synthesis 680 ms; it started at 11.407 s.
  - The typo was cancelled while queued 1 ms later, as the correction began.
  - Only the first sentence and "Second has a typo." were spoken (synthesis 255 ms, started 20 ms after
    the first finished). The typo was never spoken.
- The revised scenario waits up to 5 s for the first sentence to start and checks the exact
  pending typo before editing. A timeout still fails the check. Headless fake-engine checks
  cover edits before and after start. The speech queue itself is unchanged.

**Manual checks (19 Dec 2026, partial coverage)**

- "Sim." at the start of a Portuguese reply was spoken in Portuguese by Faber.
- The highlight moved through the Portuguese and English sentences as each was spoken. An English
  voice was audible.
- Pause, then a new reply: paused in the middle of Box 1, then created and typed a reply in Box 2.
  Box 2 stayed paused; on Resume only the new reply was spoken, and the old text stayed in Box 1.
- With Finder active before entering Box 2, ⌥⌘Return gave focus back to Finder.
- Not tested in this session: the full in-app self-test (including the Portuguese highlight and
  `pausenew` scenarios), New Reply/Clear while paused in the same box, typing resumed after a pause in
  the same box, notes, Kokoro loading labels, hover and first click on the header.

The earlier problems with the highlight and with ⌥⌘↩ did not appear on this build. That fits with the
older running copy being the cause, but timings weren't recorded.

**First manual typing session (19 Dec 2026)**

- Text wrapped in the box. Faber (Portuguese) and Kokoro af_heart (English) were audible.
- **The highlight seemed to stay on the opening greeting ("Olá, …")** while speech moved on to the second and third
  sentences.
- **⌥⌘↩ did not return to Finder.** The menu bar still showed Skydive Companion and the cursor
  stayed in the box. A try during speech looked the same.

Findings, checked without opening the app:

- The running executable predated the tested build. It lacked the focus-return command, and its
  highlight is the old drawing that could stay on the first sentence. This is very likely why both
  symptoms appeared, but it isn't proven: no event log was being written.
- In the current build the shortcut is mapped correctly. `scripts/menucheck.sh` sends real key
  events through AppKit's matching on the app's real menu, with the activation itself replaced by a
  recorder so nothing changes on screen:
  - ⌥⌘ Return, ⌥⌘ keypad Enter and ⌥⌘ fn-Return all trigger "Return to Previous App" (Finder);
  - ⌘ Return triggers "Speak Pending Text Now" instead;
  - no two menu items share a shortcut.
- Hardened anyway, because the old call (`activate()` from another app) can be ignored on macOS 14+:
  - focus return now uses cooperative activation, and reports a refusal or a failed switch;
  - the Enter key works too;
  - the running build is shown in the menus, with a warning when it is out of date;
  - `scripts/build.sh` warns about a running copy;
  - opt-in diagnostics without reply text.
- The later build returned focus to Finder in manual use. The full in-app run also
  verified the Portuguese highlight with Faber.

The earlier notes report 58/58 logic checks and passing layout and menu checks.
See the [verification summary](../README.md#test-history) for the later counts.

More observations from the same real use (older copy), reproduced with the older and the current
logic code (fake voices, no app):

- **A paused old reply spoke before the new one on Resume.** Pause is app-wide, and all boxes share one
  queue in commit order. Both versions behave the same:
  - new reply typed in another box: old sentence resumes, old second sentence, then the new reply;
  - new reply typed below in the same box without clearing: same order;
  - same box cleared first (⌘K): the old reply is dropped, and only the new one is spoken.
- **Decision (19 Dec): "the new reply wins".** Now implemented in the current build: while paused, a
  new reply drops the older reply's pending audio and keeps its text; the new reply waits for Resume.
  Logic checks cover another box, the same box after a typing pause, the same reply continuing (nothing
  dropped), and no pause (order unchanged). The later full run passed all three `pausenew` checks.
- **A new box started paused.** It inherits the app-wide pause: its text queues and its status says
  "Paused" until Resume. New boxes don't resume speech. Both versions behave the same.
- **"Sim." in Kokoro English, then the next sentence in Faber.** The older copy guesses "Sim." as
  English (fewer than 12 letters, no Portuguese-only letters, so it follows the previous language).
  Kokoro takes English, and the next sentence is Portuguese, so Faber reads it. The current build
  guesses "Sim." as Portuguese, so both go to Faber (also seen in the in-app self-test).

**Round after the 19 Dec feedback, in the real app: 72 passed, 1 failed** (19 Dec 2026, volume 0.05,
macOS voices first, then Kokoro):

- All earlier scenarios passed again: streaming, pauses, edits, stop, mute, clear, pause, two boxes,
  Markdown, Portuguese, layout and voices. Stop took 9 ms, Clear 4 ms, closing a box 1 ms.
- `newreply`, 7/7:
  - New Reply stopped speech 1 ms after the click and emptied the box;
  - the old text was in Earlier Replies, and the focus stayed in the box;
  - only the new reply was spoken afterwards;
  - automatic new reply: no split without a pause, a new reply after the pause.
- `note`, 6/7:
  - the note held the text, was muted, and showed no speech controls;
  - the box emptied, kept the focus, and its speech stopped;
  - nothing in the note was spoken;
  - an earlier reply opened as a note, and Close All Notes closed only notes.
  - **Failed: "the note sits behind the box".** The check read the window order from
    `NSApp.orderedWindows`, which leaves panels out, so it found neither window. It now uses
    `NSWindow.windowNumbers`. **Re-run of `note` alone: 7/7**: the box was frontmost (0), the note
    right behind it (1). No test preferences were left behind.
  - A note seen briefly *over* the box during that run was the second note, the one opened from
    Earlier Replies. It opens in front by design, and Close All Notes closed it about 0.3–0.5 s later.
    Event log: the Keep-as-Note note was created at 4.09 s and checked behind the box at 4.51 s. The
    earlier reply opened at about 8.3 s, and Close All Notes ran at about 8.5 s. At the end only the
    box remained.
- Self-test input and timing:
  - In self-test mode the companion never activates itself, and its keys go straight to its own box
    windows. So switching apps doesn't redirect them.
  - A stray keystroke into a test box would have broken an exact-text check, and none did.
  - Concurrent load may have affected timings (for example, Kokoro's 11.7 s start against 7.9 s
    before); the logs can't tell.
- `shortlang`, 4/4: "Yes." en; after it, "Sim. Vou verificar…" was pt, pt with one voice; then "Ok."
  stayed pt.
- `highlight`, 4/4: the highlight was on each of three lines while it was spoken (y 12 → 42 → 72), and
  gone after.
- Kokoro: ready offline in 11.7 s this time. t1 − t0 was 310–370 ms from the '.', synthesis 266–314 ms.
  Speech started about 1.55 s before the last key.
- After the run, the self-test left `autoNewReplyAfter = 0` in the preferences (the default, so no
  behavior change). It was removed by hand, and the self-test now restores it correctly.

Checks without the app (same round):

- Logic checks (`CompanionChecks`): **57/57**. New cases cover:
  - short chunks: "Sim." → pt, "Yes." → en, "Ok." follows the previous language or the text after it,
    "Done." → en;
  - "Sim. Vou verificar…" → pt, pt;
  - one engine per reply, with fake engines;
  - Earlier Replies: limit, no blanks, no duplicates, titles;
  - the automatic-new-reply rules.
- Headless check (`scripts/layoutcheck.sh`): passed with nothing shown on screen. New cases cover:
  - Highlight: it moves to the next sentence with no text change, is painted only on the current
    sentence (checked in pixels), stays inside the box after a resize, and clears.
  - Header at 380 and 600 pt:
    - every button is at least 30 × 30 pt; none overlaps another or leaves the header;
    - the status capsule keeps at least 60 pt;
    - icons are 16 pt;
    - a click on each button reaches it, also where the hidden title bar is;
    - a note shows only ✕ and ⋯.

**Previous round, in the real app:**

**End-to-end self-test on the baseline build: 51 passed, 0 failed** (19 Dec 2026, volume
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

- The self-test's "focus stays in the box" checks the text view inside its window. They don't check
  system keyboard focus, because the companion never becomes the active app in self-test mode.
- **`kokoro-wait`, run alone (authorized, 19 Dec 2026, `build-test/`, volume 0.05): 7/7 passed.**
  - While loading, the voice summary and the box capsule read "EN Kokoro loading… Samantha until
    ready · PT Faber".
  - The English sample asked meanwhile waited, with nothing spoken.
  - Once ready, it played once with Kokoro (synthesis 1.06 s; started 1.25 s after ready).
  - The notice changed to "EN Kokoro af_heart · PT Faber".
  - **Kokoro loaded in 49 s under heavy load (8–12 s earlier).** App launch took 4.7 s versus 0.6 s.
- The `kokoro-wait` self-test scenario (run alone; it isn't part of `all`
  because Kokoro must still be loading when it begins):

  ```bash
  "build-test/Skydive Companion.app/Contents/MacOS/SkydiveCompanion" --selftest kokoro-wait --volume 0.05 --log /tmp/kw.jsonl --report /tmp/kw.json
  ```

  While Kokoro loads it checks:
  - the voice summary and the box's status capsule say "Kokoro loading… *voice* until ready";
  - the English sample asked meanwhile waits, with nothing spoken.

  Once Kokoro is ready it checks:
  - the sample plays once, with Kokoro;
  - the loading notice is gone.

  Hover and first click on the header stay a manual check with the real mouse.
- Manual hover and first-click checks passed for the following controls:
  - play/pause, stop, mute/unmute;
  - language, New Reply, options (⋯), close.
- **Keep as Note** (⇧⌘K) was confirmed in later QA. It creates a muted note
  behind the original box and clears the box. The down-left offset is limited at
  screen edges. An empty box beeps. Move the original box to see the note.
  "Keep Boxes on Top" is a separate setting. Focus return, the
  highlight in both languages and "new reply wins" were seen working in one real session (see "What was
  tested").
- The box must have keyboard focus to receive text. If another box or app takes focus, typing goes
  there.
- Heard audio can't be undone. Edits to text already spoken only speak the replacement.
- Language is guessed per chunk. A single sentence that mixes English and Portuguese is read in one
  voice. An ambiguous short opener ("Ok.", "Hmm.") follows the previous reply's language.
- The highlight marks the chunk handed to the voice (sentence or phrase), not each word.
- "Return to Previous App" returns to the app that was in front *before the box*. If Skydive
  activated the box, that is Skydive.
- One queue for all boxes: replies typed into two boxes at the same time are spoken interleaved in
  commit order, not box by box.
- English macOS voices visible to the app are standard (robotic) ones; "Voice 4" isn't available to
  the app. Kokoro is English only, took 8–49 s to start in recorded runs, and is launched from a folder in Documents,
  so macOS may ask once for Documents access when the app is opened normally.
- Kokoro offers only voices already cached (af_heart). Other Kokoro voices, including its Portuguese
  ones, would need a download.
- Global shortcuts (⌃⌥⌘ …) are registered but were not exercised by the self-test.
- Latency is engine-reported (`didStart`), not measured acoustically; tests ran at volume 0.05.
- Older builds used the generic macOS app icon.
- Ad-hoc signed local build; not notarized.
