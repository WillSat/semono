# Semono

A lightweight menu bar app with a floating pixel-art HUD for macOS.

<p align="center">
  <img src="docs/images/semono-hero.png" alt="Semono HUD, Settings and Device Information" width="49%">
  <img src="docs/images/semono-promo-en.png" alt="Semono feature overview" width="49%">
</p>

## Features

- Floating HUD with CPU, GPU, power, temperature, fan speed, memory usage, compressed memory, swap, disk and network metrics.
- Four-corner positioning with independent horizontal and vertical margins, plus optional full-screen Spaces.
- Menu bar readout: CPU / GPU / PWR / MEM / CMP / NET / CPU, GPU or battery temperature / icon only, with a Show HUD toggle.
- Device Information window for browsing `system_profiler` categories, with search and grouped fields.
- Tools window with live memory and temperature monitors and optional rounded bottom corners for the built-in display.
- Sampling follows what is on screen, so hidden surfaces do not keep their metrics alive.
- Native Settings window for appearance, columns, menu bar, position and startup.

### HUD

The default four columns occupy 232 × 43 points at the standard font size.
The HUD defaults to the dark theme and five color levels. Appearance settings
let you enable a continuous color scale and choose an installed fixed-pitch
face or one of four SF Mono weights. Labels and arrows use a single neutral color. The rectangular HUD updates
changed readings immediately and reuses cached images for repeated values.
HUD temperature reads share regular refreshes when other metrics are active.
At the default 2-second interval, temperatures refresh every 4 seconds unless
Temperature Monitor is open.

### Memory

The HUD shows memory usage (MEM), compressed memory (CMP) and swap in use
(SWAP). For example, `CMP 2.3G` means compressed data occupies 2.3 GB of RAM.
MEM already includes this amount. Select **Settings → Menu Bar → Compressed
Memory** to show CMP in the menu bar. Memory pressure remains available in
**Tools → Memory Monitor**.

### Refresh and fans

The default refresh interval is 2 seconds. The HUD offers 1, 2 and 3 second
presets plus a custom interval. Older 4, 5 and 10 second presets reset to 2
seconds. Existing custom intervals are preserved.

Enable **Settings → Columns → Fans** to see the reported fan count (FAN)
and the speeds of the first two fans (F1 and F2) in RPM. This optional
column is off by default. A stopped fan shows 0. Unavailable readings show
a dash. Semono reads undocumented AppleSMC keys through IOKit and never
changes fan settings. Availability depends on the hardware and OS version.

### Temperature

The default HUD column shows CPU, GPU and battery temperatures in °C.
CPU and GPU values average the available sensors on supported Apple Silicon
models. The helper reads AppleSMC through a private, read-only interface and
reads battery data from IOKit. Availability varies by Mac and macOS version.
Missing values appear as a dash. No administrator privileges are required.

Tools → Temperature Monitor shows sensor details and up to 15 minutes of
in-memory history. It samples every three seconds while open. Otherwise the
HUD and menu bar request only the temperatures they display, at most once
every three seconds during regular sampling.

## Languages

Emoji 🎉 · 简体中文 · 繁體中文 · English · 日本語 · 한국어 · Español

The default matches the system language and falls back to English when unsupported.

## Install

The release is ad-hoc signed (no Developer ID). After moving Semono.app to Applications, clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/Semono.app
```

## Build

Requires macOS 26+ and an Xcode toolchain (Swift 6).

```bash
./build.sh debug
open .build/Semono.app
swift test
```

For a signed release:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh release
```

## License

[MIT](LICENSE)
