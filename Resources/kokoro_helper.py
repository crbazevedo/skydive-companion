#!/usr/bin/env python3
"""Kokoro TTS helper for Skydive Companion.

Protocol: JSON lines on stdin/stdout.
  -> {"op": "synth", "id": 7, "text": "Hello.", "speed": 1.0}
  -> {"op": "cancel", "id": 7}
  -> {"op": "quit"}
  <- {"event": "ready", "load_ms": 8123, "voice": "af_heart"}
  <- {"id": 7, "ok": true, "path": "/…/7.wav", "synth_ms": 310, "audio_ms": 1820}

Offline only: uses the already-cached Kokoro-82M weights and voice; never downloads.
"""
import json
import os
import queue
import sys
import threading
import time
import warnings

os.environ.setdefault("HF_HUB_OFFLINE", "1")
os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
os.environ.setdefault("PIP_NO_INDEX", "1")
warnings.filterwarnings("ignore")

out_dir = sys.argv[1] if len(sys.argv) > 1 else "."
voice = sys.argv[2] if len(sys.argv) > 2 else "af_heart"
_out_lock = threading.Lock()


def emit(obj):
    with _out_lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()


t0 = time.time()
try:
    import numpy as np
    import soundfile as sf
    from kokoro import KPipeline

    pipe = KPipeline(lang_code="a")
    for _ in pipe("Ready.", voice=voice):  # warm-up (loads the voice)
        pass
except Exception as e:  # noqa: BLE001
    emit({"event": "error", "error": repr(e)})
    sys.exit(1)
emit({"event": "ready", "load_ms": int((time.time() - t0) * 1000), "voice": voice})

jobs = queue.Queue()
cancelled = set()
lock = threading.Lock()


def reader():
    for line in sys.stdin:
        try:
            req = json.loads(line)
        except Exception:  # noqa: BLE001
            continue
        op = req.get("op")
        if op == "cancel":
            with lock:
                cancelled.add(req.get("id"))
        elif op == "synth":
            jobs.put(req)
        elif op == "quit":
            break
    jobs.put(None)


threading.Thread(target=reader, daemon=True).start()

while True:
    req = jobs.get()
    if req is None:
        break
    rid = req.get("id")
    with lock:
        if rid in cancelled:
            cancelled.discard(rid)
            emit({"id": rid, "ok": False, "cancelled": True})
            continue
    try:
        a = time.time()
        parts = []
        for _, _, audio in pipe(req.get("text", ""), voice=voice, speed=float(req.get("speed", 1.0))):
            if audio is not None:
                parts.append(audio.detach().cpu().numpy() if hasattr(audio, "detach") else np.asarray(audio))
        if not parts:
            emit({"id": rid, "ok": False, "error": "no audio"})
            continue
        wav = np.concatenate(parts)
        path = os.path.join(out_dir, f"{rid}.wav")
        sf.write(path, wav, 24000, subtype="PCM_16")
        emit({"id": rid, "ok": True, "path": path,
              "synth_ms": int((time.time() - a) * 1000), "audio_ms": int(len(wav) / 24.0)})
    except Exception as e:  # noqa: BLE001
        emit({"id": rid, "ok": False, "error": repr(e)})
