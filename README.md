# SyncSurround

**Transform multiple Macs into a synchronized, distributed speaker system.**

SyncSurround captures system audio from one Mac (the host) and streams it to any number of connected Macs (clients) over your local network — all in perfect sync — enabling ad-hoc surround sound using devices you already own.

---

## Quick Start — Just Double-Click

### Prerequisites
- **macOS 13** (Ventura) or later
- **Xcode Command Line Tools** — if not already installed, macOS will prompt you automatically on first launch

### Run the App

1. Open the **SyncSurround** folder
2. Double-click **`SyncSurround.app`**
3. That's it!

On first launch, the app automatically compiles itself (takes ~1-2 minutes) and shows a progress notification. After that, it opens instantly every time.

To install permanently, drag `SyncSurround.app` into your `/Applications` folder.

---

## For Developers

If you prefer building from source manually:

**Option A — Terminal:**
```bash
cd SyncSurround
chmod +x build.sh && ./build.sh
```

**Option B — Xcode:**
```bash
cd SyncSurround
open Package.swift
```
Select **`SyncSurroundApp`** from the scheme picker and press **Cmd+R**.

---

## How It Works

1. **Host** creates a room — system audio is captured via ScreenCaptureKit
2. **Clients** discover the room via Bonjour (zero-config) or enter a 6-digit room code
3. Audio is streamed over UDP with precision timestamps
4. Clients play back audio synchronized within **< 5ms** of each other
5. Host assigns surround channels (FL, FR, C, LFE, RL, RR) to each device

---

## Architecture

- **Star topology** (v1): One host, multiple clients
- **NTP-style clock sync** with EMA filtering and drift compensation
- **UDP unicast** with 32-byte timestamped packet headers
- **Adaptive jitter buffer** (5–50ms dynamic depth)
- **Forward Error Correction** (Reed-Solomon, N=4 M=1)
- **CoreAudio AudioUnit** for sample-accurate playback

See the [HLD/LLD document](SyncSurround_HLD_LLD_Implementation_Plan.docx) for full technical details.

---

## License

MIT
