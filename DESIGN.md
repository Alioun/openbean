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

# Design System: OpenBean

## Overview

OpenBean uses stock SwiftUI and system styles throughout, and follows the system light or dark appearance. The Mac window is a `NavigationSplitView` with a sidebar, a recording list and a detail pane, as in the reference screenshot of the "On recorder" filter. The iPhone app is a `TabView` with Heart mode, Recordings, Recorder and Settings.

## Colors

The only brand color is the asset-catalog `AccentColor` (sRGB). It fills the selected sidebar row, prominent buttons, the onboarding page dots and the playback waveform. Everything else uses semantic styles: `.secondary` for metadata and `.red` for sync errors.

## Typography

System text styles only. Row titles use `.body.weight(.medium)` with a `.callout` secondary subtitle. Metadata uses `.caption`, and the sync popover uses `.caption2`. Durations, counts and clocks always use `.monospacedDigit()`.

## Components

- **Toolbar sync button.** It is the window's only sync entry point. Idle, it reads "Sync N new". While downloading, it shows a small circular `ProgressView(value:)` and "4 of 4 · 17 min". A click opens a 260 pt popover with a linear `ProgressView`, "Downloading 2 of 5, about 12 min left" and the Wi-Fi suggestion. On failure it becomes "Retry sync".
- **Sidebar recorder footer.** A `safeAreaInset` at the sidebar's bottom shows the device name in `.callout.weight(.medium)` and one `.caption` status line such as "Connected · 100% · Syncing 4 of 4". It has no buttons and opens the Recorder page.
- **List rows.** The trailing status slot holds a mini circular progress ring while transcribing and `arrow.down.circle` for a recording still on the recorder. The list footer is a centered `.caption` count and total duration.
- **Not-downloaded detail.** A `.headline` label with `arrow.down.circle`, a `.borderedProminent` "Download over Bluetooth" button with a `.caption` time estimate, and "Download over Wi-Fi (faster)…" for recordings over 10 minutes.
- **iPhone Recorder tab.** A sync row with a labelled linear `ProgressView` "Downloading 2 of 5" and a `.caption` KB/s readout.

## Do's and Don'ts

### Do:
- **Do** use system controls, `ProgressView`, `ContentUnavailableView` and SF Symbols, and keep sync progress in the toolbar button, its popover and the sidebar footer.
- **Do** phrase estimates with `SyncStatus.phrase` so every place says the same "about 12 min".

### Don't:
- **Don't** add custom colors, fonts or a second sync entry point in the Mac window.
