# From keystrokes to speech

[Back to the README](../README.md) · [Editable SVG](assets/architecture.svg) · [Controls and test history](reference.md)

![A focused editor receives typed text. One queue selects a local speech engine and sends playback status back to the editor.](assets/architecture.svg)

## Diagram sources

The SVG contains editable text, groups and connectors. Edit it directly in a text
or vector editor. It has no external assets or rendering dependencies.

| Boundary | Implementation |
|---|---|
| Manual input → editor | [BoxController](../Sources/SkydiveCompanion/BoxController.swift) receives text storage edits from the focused AppKit editor. [MarkdownStyler](../Sources/SkydiveCompanion/MarkdownStyler.swift) formats the visible text. There is no screen capture or drawing input. |
| One tracker per box | [ReplyTracker](../Sources/CompanionCore/ReplyTracker.swift) tracks edits and pending ranges. [TextChunker](../Sources/CompanionCore/TextChunker.swift) finds stable phrases using punctuation and typing pauses. [SpeechText](../Sources/CompanionCore/SpeechText.swift) prepares spoken text and helps classify English and Portuguese. |
| One queue for all boxes | [AppDelegate](../Sources/SkydiveCompanion/AppDelegate.swift) registers the available engines. [SpeechQueue](../Sources/CompanionCore/SpeechQueue.swift) orders playback, cancels superseded items and can prepare later phrases while one plays. |
| macOS voices | [Engines.swift](../Sources/SkydiveCompanion/Engines.swift) uses AVSpeechSynthesizer. [VoiceCatalog](../Sources/SkydiveCompanion/VoiceCatalog.swift) selects among installed voices, including Faber via Piper. A legacy NSSpeechSynthesizer is available as a last fallback. |
| Optional Python process | The Swift Kokoro engine exchanges JSON Lines over pipes with [kokoro_helper.py](../Resources/kokoro_helper.py). The helper uses cached weights offline and returns a temporary WAV path. Swift plays it with AVAudioPlayer. |
| Playback → highlight | The engine start event reaches the queue, then the owning tracker. The box highlights the corresponding text range through [TextArea](../Sources/SkydiveCompanion/TextArea.swift). This is phrase-level timing reported by the engine. |

## Optional English voice

Kokoro requires an existing Python environment with `kokoro`, NumPy, SoundFile
and their dependencies. The [default interpreter](../Sources/SkydiveCompanion/Settings.swift)
is `~/Documents/Skydive/kokoro-tts-test/bin/python3`. The voice catalog looks under
`~/.cache/huggingface/hub/models--hexgrad--Kokoro-82M/snapshots/` for voices such as
`af_heart`. These files and Piper are not bundled. Recorded Kokoro startup times
were 8–12 seconds in earlier runs and 49 seconds under heavy load.

## Local verification

From the repository root, run these checks without launching the Companion:

```bash
swift run -c release CompanionChecks
./scripts/layoutcheck.sh
./scripts/menucheck.sh
```

Headless checks simulate speech and focus activation. They cover note geometry.
For visual verification, pin from both expanded and compact boxes near the screen
edge and move the original box aside. See the [recorded runs](reference.md#what-was-tested).

The default build replaces the bundle in `build/` and attempts ad-hoc signing.
To build separately, use `APP_DIR=build-test ./scripts/build.sh`. Both copies share
preferences. A separate output path alone does not isolate a QA run. Opening a second copy may bring the running one forward. Check **Build**
in the app menu. The in-app suite opens windows, types and plays audio. Run it only
with approval. Recheck the full suite with Kokoro, then separately check startup
and cancellation of a waiting sample.

Keep development on a review branch and the repository private during testing.
Merge only after headless checks, an authorized in-app run and owner approval.
Exclude builds, logs, environments and models as listed in [.gitignore](../.gitignore).

## Artwork

The [Companion icon](assets/Companion-icon.png) is the project's own transparent
artwork. The build generates the Finder and Dock icon from this PNG.
Skydive Companion is an independent project.
