<img src="assets/icon.svg" width="64" height="64" alt="">

# usnap

Ultra-lightweight native macOS screenshot & annotation app — built in Swift, AppKit, and CoreGraphics with **0.0% idle CPU**, **~10 MB idle RAM**, and a **`~1 MB` app bundle**.

## Install

```bash
brew install --cask latentmode/tap/usnap
```

Or download the latest Apple-notarized macOS DMG (`usnap-1.0.1-arm64.dmg`) from [GitHub Releases](https://github.com/latentmode/usnap/releases).

## Features

- **Instant capture with live selection square**
  - `⌥⌘5` — Capture Area / Square (draws live dual-contrast frame, corner brackets, and pixel dimensions; hold `Shift` for 1:1 square)
  - `⌥⌘6` — Capture Fullscreen
  - `⌥⌘V` — Open screenshot directly from Clipboard
  - Drag & drop any image onto the menu bar icon or editor canvas, or open via Finder (**Open With → usnap**)
- **Fast annotation tools**
  - **Tapered Arrow (`A`)** — sleek tapered shaft with swept-back chevron arrowhead
  - **Rectangle (`R`)**, **Line (`L`)**, **Ellipse (`O`)**, **Freehand (`P`)**
  - **Outlined Text (`T`)** — bold high-contrast text with crisp white halo & soft drop shadow
  - **Text & Arrow Callout (`C`)** — drag an arrow and immediately type a label at its tail
  - **Pixelate / Gaussian Blur (`B`)** — redact sensitive info with cached blur patches
  - **Crop (`K`)** & **Resize** — interactive rule-of-thirds crop & aspect-locked resize with full Undo/Redo
- **One-keystroke export**
  - `⌘C` — Copy the full Retina annotated screenshot directly to clipboard (`~40 ms` at 2560×1440)
  - `⌘S` / `⇧⌘S` — Quick Save / Save As (`.png` or `.jpg`)
  - Bottom-right drag handle to drop the marked image straight into Slack, Finder, or any app
- **Native macOS Liquid Glass & Performance**
  - Native SwiftUI macOS Liquid Glass chrome floating over a GPU-layered (`CALayer`) 120Hz canvas
  - Zero background daemons, polling loops, Electron, or cloud SDKs
  - Releases image buffers & CoreImage caches immediately when editor windows close

## Build from Source

```bash
./scripts/build-app.sh --install
open -a usnap
```

## Run Tests

```bash
swift test
```
