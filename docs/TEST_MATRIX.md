# Device & regression matrix

Run this before calling a build “trustworthy”. The unit tests cover the pure
math, protocol parsing, and sampling policy; this matrix covers the parts that
only real hardware and Spaces can exercise.

## Hardware

| Machine | Why |
|---|---|
| Apple Silicon laptop (M-series) | Battery power telemetry, Wi-Fi RSSI |
| Apple Silicon desktop (Mac mini / Studio) | Check PSTR without a battery. Expect watts when supported and `—` otherwise. |
| Intel Mac (if supported by the target macOS) | GPU/telemetry paths differ |
| Multi-GPU / eGPU machine | `IOAccelerator` order and `Device Utilization %` availability |

## Network

- Check Wi-Fi (including RSSI), Ethernet, iPhone USB/Bluetooth tethering
  and offline. Enable a VPN over each physical link. The HUD and menu bar
  should retain the physical label and use the same interface for rates.
  A tunnel without an identifiable hardware route should show dashes.
- Switch interfaces while the HUD is visible; the first tick after a switch
  must be a dash/zero and never a spike.
- 1 GbE and 10 GbE (or as close as available). Leave a large transfer running
  for several minutes and compare against `netstat -ib`; the counter must not
  wrap every ~34 s (1 GbE) or ~3.4 s (10 GbE).
- Sleep/wake, screen lock/unlock, and a manual clock change: rates must not
  jump or become negative.

## Displays / Spaces

- Select two displays at different scales, then disconnect and reconnect
  each one. Only selected displays should show a HUD. Switch to Follow
  Pointer and cross the boundary while dragging. Switch back and check that
  the previous choices return. Confirm Hide When Near affects only the
  nearby overlay and sampling continues for any other visible overlay.
- Full-screen app with “Show in fullscreen” on and off.
- Stage Manager / Mission Control Space changes.

## HUD rendering and power

- Compare light and dark themes at 1× and 2× backing scale. Check all columns,
  missing readings, 100% CPU, three-digit temperatures, and GB/s transfers.
- Check square corners, consistent label and arrow color and instant updates.
  Change the font, theme and display scale and check for stale cached readings.
- Enable Hide When Near and Screen Corners together. After the pointer rests,
  move it into and out of the HUD, including during a drag and across Spaces.
  Confirm both features share one 100 ms timer during movement and the timer
  stops after the pointer rests when event monitoring is available.
- Adjust opacity while the readings stay constant. The background and border
  should change without rebuilding the labels or value layers.
- Compare CPU time and wakeups at the same interval and with identical columns.
  At 2 seconds the HUD shares every second tick with temperature sampling.
  Opening Data Monitor & Statistics should reuse those ticks.

## Windows and HUD position

- With only the HUD visible, confirm there is no Dock icon. Open the monitor,
  then open Settings with Command-comma. Check the Semono application menu
  and Dock icon. Minimize one window and close the other. The icon should
  remain until the last window closes. Reopen a window and repeat with
  the HUD hidden. Screen Corners and status menus should never affect this.

- With another app frontmost, open Device Information and Settings from the
  menu bar. Both windows must come to the front instead of opening behind the
  other app.
- Choose each HUD corner in Settings and confirm the HUD moves there
  immediately. Quit/relaunch and confirm the chosen corner persists.
- Bottom corners must sit on the bottom of the whole display, beside a bottom
  Dock, not above the Dock's reserved area.
- Right corners must anchor by their right edge: widen the HUD (more columns or
  a larger font scale) and confirm it grows leftwards without crossing the
  right screen edge.
- Set horizontal and vertical margins independently (0 by default) and confirm
  the HUD moves by exactly that many points from the anchored edges.
- Change columns or font scale; the auto-sized HUD must stay anchored in the
  chosen corner.
- Multi-display: the corner is the area of the display the HUD is on.

## Refresh gating

- Put the displays to sleep while keeping the Mac awake. Check that the
  helper exits, the monitor stops sampling, and the pointer
  timer and menu bar probes stop. Check that a background system wake leaves
  sampling paused until the displays wake. Verify fresh CPU, disk and network
  baselines after wake.
- With a 0.10 s refresh interval, check power alone and then fans alone.
  In the first 1.95 seconds expect two power requests or one fan request.
  With Compute enabled, GPU should still update on the faster ticks.
- At a 100 s interval, open and close Data Monitor & Statistics several times and
  change network paths. Unrelated HUD readings should keep their deadlines.
- HUD hidden, menu bar metric CPU: only CPU is read. GPU/disk stay dashes and
  no `stats_helper` read is issued.
- Hide the HUD with an icon-only menu bar. Sampling stops immediately and
  `stats_helper` exits after a two-second grace period. A shorter hide
  should reuse the same child. Reveal the HUD and verify readings resume.
- Change the refresh interval from 100 seconds to 1 second while sampling.
  The change should take effect immediately. Changing a different column
  should preserve continuous CPU, network and disk measurements.
- With the default HUD columns, the helper receives `temp` and `gpu+power` and leaves
  both disk fields unavailable. Enable storage to switch to `all`.
- With the HUD visible and the menu bar metric covered by a HUD column,
  verify that there is no periodic menu bar window-list scan. Repeat with
  an icon-only menu bar and the HUD hidden. With a standalone metric,
  verify immediate response to Space and occlusion events and a five-second
  fallback probe when idle.
- Enable both corner masks and Hide When Near. Check both hide and restore
  distances, click-through behavior, stationary pointer after moving the HUD,
  and recovery after switching Spaces.
- HUD visible, menu bar hidden by a full-screen Space (Show in fullscreen on):
  the HUD columns keep refreshing; the status bar metric does not.
- Show in fullscreen off, inside a full-screen Space, HUD hidden:
  - menu bar visible with a metric: only that metric is sampled;
  - menu bar visible with the Semono mark: nothing is sampled;
  - menu bar itself hidden: nothing is sampled.
- Toggle Show HUD from the menu bar; the checkmark, window visibility, and
  sampling scope must all change together, and the state must survive relaunch.
- Hover each status menu item in light and dark appearances. Icons should
  follow the highlighted text color and return to normal on mouse exit.
  In icon-only mode, check that the chart has a lower-left origin.
- Menu bar metrics: CPU/GPU/PWR/MEM, CMP (compressed bytes), NET (connection type,
  Wi-Fi RSSI, down/up speed), and icon-only. The network item is allowed to be
  wider than the other readouts.
- Settings: the sidebar pages (HUD, Appearance, Columns, Menu Bar, General)
  use the same card/header language as Device Information; every control must
  apply immediately.

## Power / thermal / memory

- Check PWR on battery, on AC while charging and on a desktop without a battery.
  Confirm `power`, `gpu+power`, `power+disk` and `all` share one milliwatt
  reading within a second. Verify that losing PSTR falls back to SystemLoad
  where available and a missing reading never becomes 0 W.
- Low Power Mode.
- Thermal pressure: idle, sustained CPU load, and a full-screen video.
- Compare CMP in the HUD and menu bar with Activity Monitor. Zero should display as 0B and an unavailable sample as a dash.
- Upgrade with the old memory pressure menu item selected. The menu bar
  should show CMP.

## Device Information

- Open it from the menu bar icon (Device Information…); the window must come
  to the front while the HUD stays visible.
- Visit every sidebar category. Empty data types must show the localized
  “No Data” state, not a blank window or an error.
- Compare a few rows against `system_profiler -json <DataType>`; byte counts,
  install dates and vendor tokens (yes/no, spdisplays_*, spairport_*) must
  be formatted, not shown raw.
- Applications, Fonts, Extensions and Frameworks are large: the first 20 rows
  must render quickly, “Show All” must expand the list, and typing in Filter
  must narrow both labels and values.
- Refresh the visible category and switch away/back: the cached report must
  update without flashing an empty state.
- Repeat with each UI language: 简体中文, 繁體中文, English, 日本語, 한국어
  and Español. Category names, menus and settings must follow the selected
  language while device names and paths stay verbatim. system_profiler
  technical field labels fall back to English for Spanish/Japanese/Korean.
- The language picker order must be Simplified Chinese, Traditional
  Chinese, English, Japanese, Korean, Spanish.
- With system language zh-Hant / zh-TW / zh-HK, Traditional Chinese is the
  default; zh-Hans / zh-CN / zh defaults to Simplified Chinese. An unsupported
  primary system language defaults to English. A legacy stored "zh" resolves
  to Simplified Chinese and a legacy "lzh" resolves to Traditional Chinese.

- Switch repeatedly between Applications, Fonts and Hardware, then close the
  window. At most one profiler should run, and closing should cancel it.
- Type a query, change languages, refresh, and clear the query. Verify that
  the count and rows always refer to the same report and query.

## Fan column and refresh presets

- Verify 2 seconds on a fresh install and on migration from 4, 5 or 10 seconds.
  Preserve 1 and 3 second presets and existing custom intervals.
- With Fans off, there should be no fan requests. Enable the column and
  check the fan count and the first two speeds on single- and dual-fan Macs.
  Distinguish a stopped fan (0 RPM) from a missing reading (dash).

## Data Monitor & Statistics

- Check the default CPU/GPU/BAT column and its independent toggle. Keep THM
  separate. On desktops, BAT must remain a dash.
- Hide the HUD and close the monitor. Each menu temperature should request only its
  own sensor group. Icon mode should let the helper exit.
- Check that left, right and Control-click show the same menu. Open the
  monitor from its first row. Confirm CPU, GPU, power, memory and temperature
  panels share one time range and that the sensor list expands.
- With the HUD hidden and Icon Only, verify a single three-second sampling
  loop. Cover, minimize and close the monitor to confirm collection stops.
  Reopen and confirm history survives, with a gap for the pause.
- Compare 1/5/15 minute and 1/6/12/24 hour ranges. Check that a short spike
  survives minute aggregation, counters do not count cached values twice
  and a new session starts with empty history.

- Hover over a chart, click to pin and scroll through all eight charts.
  Check the selected column, missing data, fanless Macs and minute averages.
  Change time ranges and confirm the pin clears.
- Compare CPU and memory rankings to Activity Monitor. Switch tabs, cover
  the window and sleep the display. Verify that process scans stop.
- Check the battery page while charging, discharging, fully charged and
  on a desktop. Check power signs, missing time estimates and cycles.
- Check the default-on alert switch, power threshold, cooldown and reset.
  Disable alerts and verify that no performance banners appear.
- With sleep disabled, test the timer, disconnect AC, wake the display,
  then test all three quit choices. Cancel authorization when restoring
  and confirm the app stays open. Restore normal sleep after testing.

## Storage & Memory widget

- Launch the app bundle, then check the widget gallery for Semono. Add the
  small widget. Check light, dark and tinted styles and all six languages.
- In WidgetKit Simulator, compare Snapshot with Timeline. Check that the
  timeline shows live disk space and only measured memory samples. Verify
  that the preview graph never enters history.
- Open `semono://monitor` from the widget with Semono quit, then again with
  Semono running and no windows open. Only Data Monitor should open. Click
  again to reuse it. If Settings is already open, it should stay open while
  Data Monitor comes to the front.
- With a team-signed build, quit and relaunch after collecting a few minutes
  of readings. Check that the widget keeps those minutes while Data Monitor
  starts a new session. Check gaps after sleep and expiry after 24 hours.
- With an ad-hoc build, check that the widget can still collect readings on
  its own timeline with the host closed.

## Preferences and updates

- Restore defaults after customizing screen corners. Confirm they reset
  and the login toggle reflects the system status even if registration fails.
- Turn off automatic updates during a pending check and during a retry
  delay. Confirm neither case starts another request. Manual checks should
  still work.

## Release

- Clean worktree, tag `vX.Y.Z`, `./build.sh release`.
- Developer ID signature, Hardened Runtime, notarization, stapling, `spctl`.
- Fresh Mac install: Gatekeeper launch, login item, HUD, settings, uninstall.
- Kill/restart `stats_helper` while the app runs; GPU/power/disk must become
  `—` and recover, with no spike.

## Long run

- 24 h and, ideally, 30 days of uptime with the HUD visible.
- Simulated CPU counters near `UInt32.max` (covered by `CPUUsageTests`).
- Use Instruments or a local `mach_port_get_refs` probe to verify that 100
  consecutive disk reads do not increase the send-right count of any
  `IOBlockStorageDriver`. Check the host port in the main process as well.
- Repeated settings open/close, Space switching, helper restarts, and display
  hot-plug; check `leaks`/Instruments for growth.
