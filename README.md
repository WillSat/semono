# Semono

Semono puts live Mac performance readings in a compact floating HUD and the menu bar.
It runs on Apple Silicon Macs with macOS 26 or later.

[Download the latest release](https://github.com/WillSat/semono/releases/latest) · [Install](#install) · [Build from source](#build)

![Numeric HUD example showing compute, CPU and GPU temperatures, battery temperature, memory and Wi-Fi activity](docs/images/semono-hero.png)

The default HUD fits four columns into **232 × 43 points**. In the example above,
the CPU is at 32% load and 42 °C. The network column shows Wi-Fi signal strength
in dBm, followed by upload (↑) and download (↓) speeds.

## Customize the HUD

- **Settings → HUD** controls corner placement, horizontal and vertical margins, full-screen visibility and refresh timing.
- **Settings → HUD → Displays** lists connected displays by name and size. Choose one or more, or turn on **Follow Pointer** to move a single HUD between displays. The primary display is the default. A disconnected display keeps its selection. If all selected displays disconnect, the HUD waits for one to return. Every HUD shares the same sampler.
- **Settings → Columns** lets you hide individual columns or add Fans and Storage. Storage shows disk reads (DR), writes (DW) and thermal pressure (THM).
- **Settings → Appearance** controls the palette, opacity, font and scale. Choose PT Mono Bold, Departure Mono, one of four SF Mono weights or another installed fixed-pitch font.

New installations use PT Mono Bold at the standard size, a dark background at
75% opacity and the Classic palette. If PT Mono Bold is unavailable, the HUD
and preview use SF Mono Bold. Other unavailable faces use SF Mono Medium.
The font picker shows the fallback after an arrow and keeps the saved choice.
Departure Mono is bundled. PT Mono Bold is used when installed.

- **Continuous Color Scale** is on by default. Choose Classic, Vaporwave,
  White → Red or Blue → Yellow. Turn it off for five discrete colors.
- **Block Display** is on by default. Stronger Wi-Fi fills more blocks.
  Turn it off to see percentages and Wi-Fi signal strength in dBm.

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
- **Tools → Screen Corners** rounds the bottom corners of the built-in display.
- **Tools → Storage Viewer** scans a folder you choose. Open a folder in the
  treemap by clicking its header or block. Area shows allocated space or
  logical size. Filter by name, zoom into grouped small items and double-click
  a file to reveal it in Finder. Unmeasured entries receive no area.
  Green markers flag items worth reviewing, such as old installers, log
  archives and cached files. Hover for the reason. Right-click any block
  to request deletion. For a grouped block choose a single item first.
  Confirm the full path to move it to macOS Trash. A folder includes all
  its children even when the map is filtered. Protected, incomplete or
  changed targets remain in place. Use Finder to put an item back.
  Duplicate comparison is opt-in for supported local media, documents and
  archives. It checks size, SHA-256 and bytes. Close Tools to discard the
  report, selected scope and exclusions. No scan runs at launch.

### Data Monitor & Statistics

**Live Monitor** shows CPU and GPU utilization, temperatures, system power,
memory usage, compressed memory and swap, network traffic, disk activity
and fan speeds. Select one of the eight small charts to see it in detail.
The charts share a range of 1, 5 or 15 minutes.
Saving history adds 1, 6, 12 and 24 hour views for CPU, GPU, power,
memory and temperatures, including battery temperature. Network traffic,
disk activity and fan speeds stay in the 15-minute live view only. Hover to compare readings at one time. Click to
pin that time while switching metrics, then click again or choose **Live** to
release it. The minimum, sample mean and maximum cover the full range.
Expand **Sensor Details** to see individual temperature sensors.

**Historical Statistics** is off by default. Only the last 15 minutes of readings stay in
memory, using the existing sampling schedule. Enable **Save Monitoring History**
in **Settings → Monitoring & Alerts** or directly in **Historical Statistics** to keep 10-minute summaries
for 24 hours and hourly summaries for six calendar months on this Mac.
The SQLite archive contains measurements, timestamps and sample counts.
Process names and individual sensor IDs are excluded.

Choose a metric and a range from 48 hours to six months. Hover or click to
inspect the mean and extremes. Select a day to inspect its hours. The weekday
chart keeps the full range for comparison. Missing readings leave gaps.
Averages use the original sample counts.

The history page uses existing HUD and menu bar readings. It never requests
extra sensors. The live monitor requests additional readings while visible.
Sampling pauses while all displays sleep, even when Semono launches or
macOS wakes for background tasks. An active external display keeps sampling
running with the lid closed. Semono submits changes at 10-minute boundaries
and saves pending data on sleep, normal quit or disabling history. A crash can
lose pending readings. Old rows expire from queries immediately and are removed
on the next weekly cleanup during a write. Turning history off stops recording
and leaves the existing archive on disk. The widget keeps its separate history.

### Desktop widgets

Launch Semono once. Control-click the desktop, choose **Edit Widgets**,
search for **Semono** and choose **Disk**, **Memory**, **Storage & Memory** or **Battery**.
All use the small size. Add Disk and Memory separately to arrange them
independently, or use Storage & Memory for both readings in one tile.

**Battery** requires read-only access to the current system Powerlog
database and its WAL and SHM files. Only the widget extension receives this
permission. Build with `SEMONO_POWERLOG=0 ./build.sh` to omit both the Battery
widget and this permission.
The widget reads only timestamps, battery levels and charging states for
the past 24 hours. It divides the total charge lost by the observed hours
without charging, including time with no change in level. It skips intervals
with a charging endpoint, rising level or a gap over one hour. The rate is
hidden when there are no qualifying intervals. Each of the 24 bars shows
the last system reading in that hour. Green shading and a bolt mark charging
hours. Semono stores no battery level, charging or Low Power Mode history. The schema is undocumented, and missing
or unavailable system data leaves gaps or an empty card.

The disk bar shows available space on the startup disk. The arrow shows the change in available
space since yesterday's last reading. The widget hides this row if yesterday
has no reading or the disk's total capacity has changed.
The memory percentage shows average memory use over the last 24 hours. Each column covers one hour,
with the newest hour on the right. A dim dot marks an hour without data.
Click the widget to open Data Monitor.

The disk and memory widgets skip sampling while all displays sleep. They keep
local history across launches. With Historical Statistics enabled, Memory and
Storage & Memory use the last 24 hours of saved 10-minute memory summaries,
including on first addition. Each summary contributes its sample count and
total to the average and to the hour of its last reading. The extension has
read-only access to the history database, its WAL and SHM files and an
enablement marker. It queries only memory summaries. When history is off,
empty or unreadable, the widgets use their own readings.
Widgets request a refresh every 10 minutes, or every 30 minutes in Low Power Mode.
This works with ad-hoc signing. macOS schedules the actual updates.
With an Apple signing identity, the app can also share up to one memory
reading per minute via the App Group for the fallback history.

### Alerts

**Settings → Monitoring & Alerts → System Alerts** is on by default. Local banners
report serious or critical thermal pressure, memory pressure warnings
and sustained high system power. Power must exceed the configured level
(default 40 W) for one minute of available readings. Alerts never start
extra power sampling. Each kind of banner has a ten-minute cooldown.

### Keep Awake with Lid Closed

On a MacBook, click the menu bar item and select **Keep Awake with Lid Closed**
to keep jobs, network activity and audio running while the display sleeps.
With no external display attached, Semono requests display sleep on lid close.
The checkmark reflects the current macOS setting.

Changing this switch requires administrator authorization. It disables system
sleep on both battery and AC power, even with the lid open, and **stays on
after Semono quits**. Keep the Mac ventilated. Select the item again before
putting the Mac in a bag.

**Settings → Monitoring & Alerts → Lid Reminder** defaults to every hour. Set a
different interval or choose **No Timer**. Unplugging power still triggers
a reminder. A reminder received during display sleep appears on wake.
When quitting, choose whether to restore sleep, keep the setting or cancel.
Restoring sleep always requires authorization. To restore normal sleep
without Semono, run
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

The default refresh interval is 2 seconds. Choose a 1, 2 or 3 second preset. Semono samples a metric only while a visible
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

简体中文 · 繁體中文 · English · 日本語 · 한국어 · Español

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

To test shared history locally, set `SIGN_IDENTITY` to an Apple Development
identity when running `./build.sh debug`. The build script signs the app and
the WidgetKit extension with the same App Group.

For a signed release:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh release
```

## License

[MIT](LICENSE)
