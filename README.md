# Compressor

Native macOS app — compress video, audio, images, PDFs, and produce optimized GIFs. SwiftUI + AppKit. No Electron. Free, no App Store, GPL-friendly stack.

## Features

- **Video** — H.264 / H.265 via ffmpeg, CRF tuned by quality slider, optional resize, web-friendly `+faststart`.
- **GIF** — top-quality output via [gifski](https://gif.ski/) (decode frames with ffmpeg → encode with gifski). Falls back to ffmpeg `palettegen`+`paletteuse` if gifski missing.
- **Images** — JPEG/PNG/HEIC/WebP/TIFF via ImageIO. PNG routed through `pngquant`, JPEG through `mozjpeg cjpeg` when available.
- **PDF** — pure native via Quartz/CoreGraphics. Re-renders pages, downsamples, embeds JPEG. Zero external deps.
- **Audio** — AAC / MP3 / Vorbis / Opus via ffmpeg.
- Drag-drop, batch queue, presets (Web / Email / Archive / Custom), strip metadata, Quick Look thumbnails.

## Build

Requires: Xcode 15+ command line tools, Swift 5.9+. Optional: Homebrew (for `pngquant`, `mozjpeg`).

```bash
# 1. Fetch ffmpeg/gifski/pngquant/mozjpeg binaries into Compressor/Resources/bin/
./scripts/fetch-binaries.sh

# 2. Build the .app
./scripts/build-app.sh

# 3. Run
open build/Compressor.app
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

- Bundled `ffmpeg` is GPL build (libx264/libx265). App therefore distributed as **GPL**.
- `gifski` — GPL-3.0. Compatible.
- `pngquant` — GPL-3.0. Compatible.
- `mozjpeg` — BSD-like (IJG). Compatible.

If you want a permissive-license app: rebuild ffmpeg LGPL (drop libx264/libx265 → use videotoolbox HEVC), drop gifski/pngquant.
