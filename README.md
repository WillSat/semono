# Semono

Semono puts live Mac performance readings in a compact floating HUD and the menu bar.
It runs on Apple Silicon Macs with macOS 26 or later.

[Download the latest release](https://github.com/WillSat/semono/releases/latest) · [Install](#install) · [Build from source](#build)

![Default dark HUD showing compute, CPU and GPU temperatures, battery temperature, memory and Wi-Fi activity](docs/images/semono-hero.png)

The default HUD fits four columns into **232 × 43 points**. In the example above,
the CPU is at 32% load and 42 °C. The network column shows Wi-Fi signal strength
in dBm, followed by upload (↑) and download (↓) speeds.

## Customize the HUD

- **Settings → HUD** controls corner placement, horizontal and vertical margins, full-screen visibility and refresh timing.
- **Settings → Columns** lets you hide individual columns or add Fans and Storage. Storage shows disk reads (DR), writes (DW) and thermal pressure (THM).
- **Settings → Appearance** controls the theme, opacity, font and scale. Choose Departure Mono, one of four SF Mono weights or another installed fixed-pitch font.

![Six-column HUD examples with dark block bars in Departure Mono and light continuous colors in SF Mono Medium](docs/images/semono-promo-en.png)

Both examples show the same readings with all six columns enabled.
**Block Display** replaces percentages with bars. **Continuous Color Scale**
blends the five colors as readings change. You can enable either option
independently. Both are off by default.

New installations use the dark theme. Labels and arrows stay neutral in both
themes. Values update without animation, and the HUD reuses cached images
when a reading repeats.

## Menu bar and tools

Click, right-click or Control-click the menu bar icon or readout to open
the same menu. Its first item opens **Data Monitor & Statistics**.
While a Semono window is open, the app appears in the Dock and has its own
application menu. Minimized windows still count. Close the last window to
return to menu bar mode. The floating HUD can stay visible throughout.

Open **User Guide → Reading the HUD** to try block display on example
readings without changing your own HUD.

- **Settings → Menu Bar** lets you pin CPU or GPU usage, power, memory, compressed memory, network traffic or a temperature. Choose the icon alone for a smaller footprint.
- **Device Information** lets you search hardware and software details from `system_profiler`.
- **Screen Corners** rounds the bottom corners of the built-in display.

### Data Monitor & Statistics

Compare CPU and GPU utilization, power draw, memory usage and CPU, GPU and
battery temperatures in a separate window. Select 1, 5 or 15 minutes or
1, 6, 12 or 24 hours. Each chart lists the current reading, minimum,
sample mean and maximum. Expand **Sensor Details** to see individual sensors.

Semono keeps a rolling history in memory for up to 24 hours per session.
Short charts use one-second buckets. Longer charts use minute averages
with a faint line for each minute’s low and high. The summary uses the
original sample counts. Only complete in-range buckets are included.

The monitor shares the HUD and menu bar sampler. When the window is closed,
minimized or fully covered, only readings already requested by the HUD or
menu bar enter history. Display sleep pauses sampling. Gaps are expected,
and quitting clears history.

### Keep Awake with Lid Closed

On a MacBook, click the menu bar item and select **Keep Awake with Lid Closed**
to keep jobs, network activity and audio running while the display sleeps.
With no external display attached, Semono requests display sleep on lid close.
The checkmark reflects the current macOS setting.

Changing this switch requires administrator authorization. It disables system
sleep on both battery and AC power, even with the lid open, and **stays on
after Semono quits**. Keep the Mac ventilated. Select the item again before
putting the Mac in a bag. To restore normal sleep without Semono, run
`sudo pmset -a disablesleep 0` in Terminal.

## Reading the metrics

### Memory

The HUD shows memory usage (MEM), compressed memory (CMP) and swap in use
(SWAP). For example, `CMP 2.3G` means compressed data occupies 2.3 GB of RAM.
MEM already includes this amount. Select **Settings → Menu Bar → Compressed
Memory** to show CMP in the menu bar.

### System power

PWR shows estimated system power in watts. Semono first reads the AppleSMC
`PSTR` sensor, including on Macs without a battery. If that reading is missing
or invalid, it tries `AppleSmartBattery` → `PowerTelemetryData` → `SystemLoad`.
A dash means neither source provided a usable value. Sensor availability
varies by model. Use a wall meter to measure AC consumption including
power supply losses.

### Refresh and fans

The default refresh interval is 2 seconds. Choose a 1, 2 or 3 second preset
or set a custom interval. Semono samples a metric only while a visible
surface needs it. Live sampling pauses when the displays sleep. The minimum
interval is 1 second for power and 2 seconds for fans. Longer refresh
intervals still apply to both.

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

With the default columns and 2-second refresh interval, the HUD reads
temperatures every other refresh (4 seconds). When the monitor is the only
active surface, it samples every 3 seconds.

## Languages

Emoji 🎉 · 简体中文 · 繁體中文 · English · 日本語 · 한국어 · Español

The default matches the system language and falls back to English when unsupported.

## Install

Download the ZIP from [GitHub Releases](https://github.com/WillSat/semono/releases/latest),
extract it and move Semono.app to Applications. The app is ad-hoc signed
and has not been notarized by Apple. If macOS blocks the app, verify the
ZIP against the SHA-256 digest in the release notes before clearing the
quarantine flag for Semono:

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
