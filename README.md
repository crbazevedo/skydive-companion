<p align="center">
  <img src="docs/assets/Companion-icon.png" width="112" height="112" alt="Companion">
</p>

<h1 align="center">Skydive Companion</h1>

<p align="center">
  <img src="docs/assets/status.svg" alt="Local prototype">
  <a href="#test-history"><img src="docs/assets/headless.svg" alt="Recorded local checks: 188/188"></a>
  <a href="#test-history"><img src="docs/assets/in-app.svg" alt="Separate QA build: 81/81 assertions"></a>
</p>

**Hear a reply while it’s being typed.** You or Skydive focus a floating box
and type directly into it. Companion highlights each spoken phrase. It never captures the
screen, drawings or chat transcript.

## Companion in action

### Lichess · Demonstrating the move c3 (1:42)

https://github.com/user-attachments/assets/3f36a89f-9b5b-472a-9668-9649c53514c4

### Gemini · A short demo

https://github.com/user-attachments/assets/f650660a-3393-4082-8e49-8d6e0539dc9e

## Quick start

On **macOS 14+**, use Swift 5.9+, Swift Package Manager, the macOS SDK, `codesign`
`sips`, `iconutil` and an installed voice. From the repository root with no copy running:

```bash
./scripts/build.sh
open "build/Skydive Companion.app"
```

This replaces the local bundle in `build/`. The prototype is not notarized.
Click a box and type two sentences separated by a space. Press **⌘ Return** to
speak pending text, **⇧⌘P** to pause or resume, and **⌘K** for a new reply.

## How it works

[![Manual typing feeds one editor per box. A shared queue routes speech to macOS or local Kokoro and signals the box to highlight the current phrase.](docs/assets/architecture.svg)](docs/assets/architecture.svg)

[Implementation and diagram sources](docs/architecture.md) · [Controls, voices and detailed test notes](docs/reference.md)

## Limits

- Keep the box focused. During pause, a new reply replaces older pending audio
  across boxes. Old text stays visible. The new reply waits for Resume.
  Edits can change queued speech, but cannot undo audio already heard.
- Short or mixed-language phrases can fool Auto. Choose **EN** or **PT** in
  **Voice & Language**. Piper and the optional offline Kokoro setup are separate.
  During Kokoro startup, English replies can use a macOS voice.

## Test history

Recorded local results, **not live CI**. [Test notes and limitations](docs/reference.md#what-was-tested)

- **188/188 headless** on this revision, with simulated speech and focus.
- **81/81 in-app assertions** in a separate QA build. Both sentences finished
  in the pause test. Manual checks covered switching voices, mute, edge pinning
  and cancelling a sample while Kokoro loaded. Pinned notes can overlap.

Independent project · [Companion artwork](docs/architecture.md#artwork)
