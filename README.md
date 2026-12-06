# Compressor

Native macOS app — compress video, audio, images, PDFs, and produce optimized GIFs. SwiftUI + AppKit. No Electron. Free, no App Store, GPL-friendly stack.

<p align="center">
  <img src="docs/screenshot-video.png" width="49%" alt="Compressing a video">
  <img src="docs/screenshot-pdf.png" width="49%" alt="Compressing a PDF">
</p>

## Install

1. Download `Compressor-x.y.z.dmg` from [Releases](https://github.com/delsallorenzo/compressor/releases/latest) (Apple Silicon).
2. Open it and drag **Compressor** to **Applications**.
3. First launch: the app is not notarized, so macOS blocks it. Right-click → **Open**, or go to **System Settings → Privacy & Security → Open Anyway**.

ffmpeg, ffprobe and gifski are bundled. Optional, picked up automatically if installed: `brew install pngquant mozjpeg ghostscript` (better PNG/JPEG, PDF "Compress" mode).

## Features

- **Video** — H.264 / H.265 via ffmpeg, CRF tuned by quality slider, optional resize, web-friendly `+faststart`.
- **GIF** — top-quality output via [gifski](https://gif.ski/) (decode frames with ffmpeg → encode with gifski). Falls back to ffmpeg `palettegen`+`paletteuse` if gifski missing.
- **Images** — JPEG/PNG/HEIC/WebP/TIFF via ImageIO. PNG routed through `pngquant`, JPEG through `mozjpeg cjpeg` when available.
- **PDF** — Lossless / Rasterize modes native via Quartz (no deps). Compress mode uses Ghostscript (`gs`) if installed: downsamples images, keeps vectors and text.
- **Audio** — AAC / MP3 / Vorbis / Opus via ffmpeg.
- **Presets** — Light / Balanced / Strong, adapted to each file type. Save your own per file type ("My presets").
- **Output** — next to the original by default, or any folder you pick. Source moved to Trash after success (toggle), original kept if compression makes it bigger.
- Drag-drop, "Open With", drop on Dock icon, batch queue, size estimate, Quick Look thumbnails.

## Build

Requires: Xcode command line tools (Xcode 26+ for `actool` to compile the `.icon`), Swift 5.9+.

```bash
# 1. Fetch static ffmpeg/ffprobe/gifski into Compressor/Resources/bin/
./scripts/fetch-binaries.sh

# 2. Build the .app
./scripts/build-app.sh

# 3. Run
open build/Compressor.app

# Release DMG -> build/Compressor-<version>.dmg
./scripts/make-dmg.sh
```

First launch: macOS Gatekeeper will refuse the ad-hoc-signed app. **Right-click → Open** the first time, then it remembers.

If macOS quarantines the bundled binaries:
```bash
xattr -dr com.apple.quarantine build/Compressor.app
```

## Run from terminal (dev mode)

If `ffmpeg`/`gifski` are on `$PATH` (e.g. via Homebrew), `BinaryLocator` finds them:

```bash
swift run Compressor
```

## Architecture

```
Compressor/
├── CompressorApp.swift          # @main entry
├── Models/
│   ├── Job.swift                # Job + Preset
│   └── JobQueue.swift           # Queue, dispatch, semaphore
├── Engines/
│   ├── BinaryLocator.swift      # Find bundled or system binaries
│   ├── ProcessRunner.swift      # async Process wrapper, stderr stream
│   ├── VideoEngine.swift        # ffmpeg
│   ├── GIFEngine.swift          # ffmpeg + gifski (top quality)
│   ├── ImageEngine.swift        # ImageIO + pngquant + cjpeg
│   ├── PDFEngine.swift          # Quartz native
│   └── AudioEngine.swift        # ffmpeg
├── Views/
│   ├── ContentView.swift        # NavigationSplitView
│   ├── DropZone.swift
│   ├── JobRow.swift
│   └── JobDetail.swift          # Preset controls + result
└── Resources/
    ├── Info.plist
    └── bin/                     # Bundled binaries (populated by fetch-binaries.sh)
```

## Distribution

App is **ad-hoc signed** (`codesign --sign -`). Free, no Apple developer account needed. Trade-off:
- ✅ Free, instant, GPL-compatible.
- ❌ First-launch friction: user must right-click → Open. No notarization → "unidentified developer" warning.

To remove the warning, get a free Apple ID, enroll in the (paid) Developer Program, and add `notarytool` step to `build-app.sh`. Out of scope here.

## Licenses

Compressor is licensed under **GPL-3.0** — see [LICENSE](LICENSE).

Bundled tools are separate programs run as subprocesses, each under its own license. Their source code is available from the links below.


- Bundled `ffmpeg` / `ffprobe` — static GPL builds by [Martin Riedl](https://ffmpeg.martin-riedl.de) (libx264/libx265). App therefore distributed as **GPL**.
- Bundled `gifski` — AGPL-3.0, from [ImageOptim/gifski](https://github.com/ImageOptim/gifski).
- Not bundled, used if installed: `pngquant` (GPL-3.0), `mozjpeg` (BSD-like), `ghostscript` (AGPL-3.0).

If you want a permissive-license app: rebuild ffmpeg LGPL (drop libx264/libx265 → use videotoolbox HEVC), drop gifski/pngquant.
