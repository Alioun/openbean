---
name: OpenBean
description: Native SwiftUI app for the soundcore Work recorder on macOS and iPhone
colors:
  accent-light: "#2D4BF0"
  accent-dark: "#7D93FF"
typography:
  detail-title:
    fontFamily: "SF Pro (system)"
    fontSize: "26px"
    fontWeight: 700
---

# OpenBean design system

## Overview

OpenBean uses SwiftUI and follows the system light or dark appearance. The Mac window has a sidebar, a recording list and a detail pane. The iPhone app has tabs for Heart mode, Recordings, Recorder and Settings.

## Colors

The only brand color is the asset-catalog `AccentColor` (sRGB). It fills the selected sidebar row, prominent buttons, the onboarding page dots and the playback waveform. Everything else uses semantic styles: `.secondary` for metadata and `.red` for sync errors.

## Typography

System text styles only. Row titles use `.body.weight(.medium)` with a `.callout` secondary subtitle. Metadata uses `.caption`, and the sync popover uses `.caption2`. Durations, counts and clocks always use `.monospacedDigit()`.

## Components

- **Toolbar sync button.** It is the window's only sync entry point. Idle, it reads "Sync N new". While downloading, it shows a small circular `ProgressView(value:)` and "4 of 4 · 17 min". A click opens a 260 pt popover with a linear `ProgressView`, "Downloading 2 of 5, about 12 min left" and the Wi-Fi suggestion. On failure it becomes "Retry sync".
- **Sidebar recorder footer.** A `safeAreaInset` at the sidebar's bottom shows the device name in `.callout.weight(.medium)` and one `.caption` status line such as "Connected · 100% · Syncing 4 of 4". It has no buttons and opens the Recorder page.
- **List rows.** A small progress ring shows an active download or transcription. Use `clock` for queued downloads, `pause.circle` for paused downloads, `arrow.clockwise.circle` after an interruption and `arrow.down.circle` for other recordings still on the recorder. The list footer shows the count and total duration.
- **Recording detail.** Before a download, show the Bluetooth time estimate and offer Wi-Fi for recordings over 10 minutes. During transfer, show the selected recording's progress in the row and detail pane. Keep the batch estimate in the toolbar.
- **iPhone Recorder tab.** A sync row with a labelled linear `ProgressView` "Downloading 2 of 5" and a `.caption` KB/s readout.

## Do's and Don'ts

### Do:
- **Do** use system controls, `ProgressView`, `ContentUnavailableView` and SF Symbols. Show batch progress in the toolbar, popover and sidebar footer. Show each recording's progress in its row and detail pane.
- **Do** phrase estimates with `SyncStatus.phrase` so every place says the same "about 12 min".

### Don't:
- **Don't** add custom colors, fonts or a second sync entry point in the Mac window.
