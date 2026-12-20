<p align="center">
  <img src="docs/assets/SkydiveMark.svg" width="72" height="72" alt="Skydive">
</p>

<h1 align="center">Skydive Companion</h1>

<p align="center">
  <img src="docs/assets/status.svg" alt="Status: local prototype">
  <a href="#verification"><img src="docs/assets/headless.svg" alt="Local headless checks: 164/164"></a>
  <a href="#verification"><img src="docs/assets/in-app.svg" alt="Last full in-app run: 79/80"></a>
</p>

**Hear a reply while Skydive is still typing it.** A floating macOS editor displays
formatted text immediately and highlights each phrase as speech starts.

The handoff is manual. Skydive focuses a box and types into it, or you can type
yourself. Companion does not capture drawings, read the screen or import a chat transcript.

## Quick start

You need **macOS 14+**, the macOS SDK, Swift 5.9+ with Swift Package Manager and
`codesign`. Start with an installed macOS voice. The Swift package has no external
package dependencies.

From the repository root, with no other copy running:

```bash
./scripts/build.sh
open "build/Skydive Companion.app"
```

The script replaces the bundle in `build/` and attempts ad-hoc signing. This prototype
is not notarized. To keep an existing bundle intact, build separately with
`APP_DIR=build-test ./scripts/build.sh`. Opening a second copy may bring the running
one forward. Check **Build** in the app menu.

## Try it

Click inside a box. Type a sentence, a space and the next sentence. The first can
start playing before you finish the second. Drag the header to move the box.

| Action | Shortcut |
|---|---|
| Speak the remaining text now | ⌘ Return |
| Pause or resume all boxes | ⇧⌘P |
| Stop and skip the rest of this reply | ⌘. |
| Mute this box | ⇧⌘M |
| Start a new reply and keep the previous text in Earlier Replies | ⌘K |
| Keep a silent note behind the box, then start fresh | ⇧⌘K or the pin |
| Speak pending text and request focus back in the previous app | ⌥⌘ Return |

## Voices

Open **Voice & Language** in the header to choose Auto, English or Português,
adjust speed and hear a sample.

| Option | Requirements |
|---|---|
| macOS voices · default | A system voice for the selected language. The development Mac used Samantha for English. |
| Faber · Brazilian Portuguese | Piper must expose Faber to macOS. Companion prefers it when available. |
| Kokoro-82M · optional English | A Python environment with `kokoro`, NumPy, SoundFile and their dependencies, plus cached weights and a voice such as `af_heart`. |

The [Python helper](Resources/kokoro_helper.py) runs offline and creates temporary WAV files.
The [default interpreter](Sources/SkydiveCompanion/Settings.swift) is
`~/Documents/Skydive/kokoro-tts-test/bin/python3`. The [voice catalog](Sources/SkydiveCompanion/VoiceCatalog.swift)
checks `~/.cache/huggingface/hub/models--hexgrad--Kokoro-82M/snapshots/`.
Piper, Python environments and models are separate from this repository.

Kokoro took 8–12 seconds to start in earlier runs and 49 seconds under heavy load.
During startup, replies can use a macOS voice. An English sample waits for Kokoro.

## What to expect

- Keep the editor focused while typing. macOS may decline a request to return focus.
- All boxes share one speech queue. A new reply during pause replaces older pending
  audio, preserves the text and waits for Resume.
- Corrections can replace queued speech. Audio already heard cannot be undone.
- Highlighting and language detection work by phrase. Short or mixed-language phrases
  may need a fixed language.
- Earlier Replies keeps up to 30 entries in memory until quit. Optional diagnostics
  record timings and state with reply text replaced by its length.

## Verification

The badges show recorded results, not live CI. Run the local checks from the repository root:

```bash
swift run -c release CompanionChecks
./scripts/layoutcheck.sh
./scripts/menucheck.sh
```

| Local check | Passed | Coverage |
|---|---:|---|
| Logic | 96/96 | Simulated speech, delayed text, pause, edits and sample cancellation |
| Layout | 48/48 | Wrapping, highlight, header and note geometry |
| Menu and test logic | 20/20 | Shortcuts, simulated focus return and Kokoro coverage checks |

**Last full in-app run (19 December 2026) · 79/80.** The queued-edit check sampled
the state before speech started. The typo was cancelled correctly. After the timing
fix, the isolated scenario passed 3/3 with Samantha and 3/3 with Kokoro. The separate
Kokoro startup scenario passed 7/7. These results predate the latest local changes.

**Still pending:** rerun the full suite with approval and verify the pin by hand
from both expanded and compact boxes. Move the original box aside and check that the
note is readable and silent. The in-app suite opens windows, types and plays audio.
A separate build still shares preferences with the installed copy.

[Detailed controls, speech rules and test history](docs/reference.md)

## Development

[CompanionCore](Sources/CompanionCore) tracks edits, segments text and schedules
speech. [SkydiveCompanion](Sources/SkydiveCompanion) contains the AppKit interface,
voice engines and in-app test scenarios.

Keep changes on a review branch. Merge only after headless checks, an authorized
in-app run and owner approval. Keep the repository private during testing.
Exclude builds, logs, environments and models as listed in [.gitignore](.gitignore).

---

Independent companion project. The [Skydive mark](docs/assets/SkydiveMark.svg)
comes from OpenAI’s Skydive app bundled with ChatGPT for macOS
(`Skydive_Skydive.bundle/Contents/Resources/SkydiveMark.svg`).
