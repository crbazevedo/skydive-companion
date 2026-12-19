# Skydive Companion

A local macOS prototype that reads a reply aloud **while Skydive is still typing it**.
Focus a floating box and type into it. The box displays Markdown-style text immediately
and highlights each sentence or phrase as speech starts. You can also type into it yourself.

The handoff is manual. Companion receives keystrokes in the focused editor. It has no
automatic access to Skydive drawings, the screen, or the conversation transcript.

## Requirements and first launch

- macOS 14 or later, the macOS SDK, Swift 5.9 or later with Swift Package Manager,
  and the local build tools including `codesign`.
- For the simplest setup, use macOS voices already available for your language.
  The Swift package has no external package dependencies.

From the repository root, with no other copy running, build and open the app:

```bash
./scripts/build.sh
open "build/Skydive Companion.app"
```

The script replaces the bundle in `build/` and attempts local ad-hoc signing.
The app is not notarized. To build separately while another copy is running, use
`APP_DIR=build-test ./scripts/build.sh`. This replaces only the bundle in `build-test/`.
Opening an app with a copy already running may bring the existing copy forward.
Check **Build** in the app menu to identify the running version.

## Try a reply

1. Click inside a box. Type a sentence, a space, then another sentence. The first can
   start playing before you finish the second. Press **⌘ Return** to flush pending text.
2. Use **Voice & Language** in the header to select Auto, English or Português,
   choose a voice, adjust speed or hear a sample.
3. Press **⇧⌘P** to pause or resume. **⌘.** stops the current box's reply and skips
   its remaining speech. **⇧⌘M** mutes that box.
4. Use **⌘K** for a new reply. The previous text stays in Earlier Replies.
   **⇧⌘K** (the pin) keeps a silent note behind the box. Move the box to see it.
5. **⌥⌘ Return** flushes pending text and asks macOS to return focus to the previous app.

## Voices and local dependencies

| Option | What it needs |
|---|---|
| macOS voices (default) | An available system voice. The development Mac used Samantha for English. |
| Faber (pt-BR) | Piper's voice extension must expose Faber to macOS. It is preferred when available. |
| Kokoro-82M (optional, English) | A pre-existing Python environment with `kokoro`, NumPy, SoundFile and their dependencies, plus locally cached model weights and a voice such as `af_heart`. |

The [default Python path](Sources/SkydiveCompanion/Settings.swift) is
`~/Documents/Skydive/kokoro-tts-test/bin/python3`. The [voice catalog](Sources/SkydiveCompanion/VoiceCatalog.swift)
looks under `~/.cache/huggingface/hub/models--hexgrad--Kokoro-82M/snapshots/`.
The [Python helper](Resources/kokoro_helper.py) runs offline and produces temporary WAV files.
The repository includes no voice models, Python environment or Piper installation.
During Kokoro startup, replies can use a macOS voice. A requested English sample waits for Kokoro.
Kokoro took about 8–12 seconds to load in earlier runs and 49 seconds in one run under heavy load.

## Behavior and limits

- The box needs keyboard focus. macOS can decline a request to return focus.
- All boxes share one speech queue and one pause state. A new reply during a pause
  replaces older pending audio, keeps the old text and waits for Resume.
- Editing queued text can replace it before playback. Audio already heard cannot be undone.
- Language detection and highlighting work by chunk. Short or mixed-language text can
  be misclassified. Select a fixed language if needed.
- Earlier Replies keeps up to 30 entries in memory until quit. Optional diagnostic logs
  record timing and state with reply text replaced by its length.

## Verification

Recorded on the development Mac on 19 December 2026:

| Check | Observed result |
|---|---|
| Headless checks | 72/72 logic, 45/45 layout and 15/15 menu and focus checks. Focus activation is simulated. |
| Last full in-app run | 79/80. The queued-edit check sampled the state before Kokoro started speaking. The typo was cancelled correctly. |
| Revised `edit-queued`, run separately | 3/3 with Samantha and 3/3 with Kokoro. |
| `kokoro-wait`, separate cold-start scenario | 7/7, including the loading indicator and deferred English sample. |
| Manual use | Faber, bilingual highlighting, priority after pause and return to Finder worked in the recorded session. The pin's effect was inconclusive by hand. |

The full suite has not been rerun since the timing fix. The separate runs do not
establish a new full-suite score. [Detailed controls, speech rules and historical test notes](docs/reference.md).

Run the logic, layout and menu checks without launching the Companion:

```bash
swift run -c release CompanionChecks
./scripts/layoutcheck.sh
./scripts/menucheck.sh
```

The in-app self-test opens windows, types sample text and plays audio. Run it only
with explicit approval, separately from normal use. For a separate bundle that still shares the app’s preferences:

```bash
APP_DIR=build-test ./scripts/build.sh
"build-test/Skydive Companion.app/Contents/MacOS/SkydiveCompanion" --selftest all --volume 0.05
```

## Development workflow

- `main` holds the last version that passed the self-test in the real app.
- Each round of changes goes on its own branch with a pull request. It is merged only after it
  passes the logic checks, the headless check and an authorized in-app self-test, and the user
  approves.
- No releases, and the repository stays private until a version is satisfactory.
- Never commit `.build/`, `build/`, `build-test/`, logs, Python environments or downloaded models (see
  `.gitignore`).

## Project layout

- `Sources/CompanionCore/` chunking (`TextChunker`), per-box edit tracking (`ReplyTracker`), the shared
  queue and engine protocol (`SpeechQueue`), speech text cleanup and language guess (`SpeechText`),
  Earlier Replies and the new-reply rule (`ReplyHistory`), event log.
- `Sources/SkydiveCompanion/` the AppKit app: boxes and notes (`BoxController`), the header
  (`BoxHeader`), design tokens (`Theme`), the wrapping text area and speech highlight (`TextArea`),
  live Markdown styling,
  engines (`Engines.swift`), voice selection, menus and global shortcuts (`AppDelegate`), the self-test.
- `Sources/CompanionChecks/` deterministic logic checks with a fake engine and clock.
- `Tests/LayoutCheck/` headless check of the text area, highlight and header, run by `scripts/layoutcheck.sh`.
- `Tests/MenuCheck/` headless check of the real main menu's shortcuts and of focus return
  (`FocusReturn.swift`), run by `scripts/menucheck.sh`.
- `Resources/kokoro_helper.py` the Kokoro bridge (JSON lines over stdin/stdout).
- `scripts/build.sh` builds `build/Skydive Companion.app`.
