# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) · [SemVer](https://semver.org/spec/v2.0.0.html)

## [3.0.0] - 2026-12-12

### Added
- Optional Smart Assist in Auto mode lets macOS manage the fans until extra cooling is needed and returns control after temperatures settle.
- The menu bar panel shows which controller is active and when control is changing hands.

### Changed
- The overview shows each fan’s measured RPM and the last minute of temperature samples, including readings collected with the panel closed. Smart Assist keeps the curve controls collapsed until you expand them.
- The CPU overview shows the average core temperature. Thermal protection still uses the hottest reading.

### Fixed
- Display sleep stops the automatic control timer until wake. Switching modes cancels pending manual slider changes.

## [2.4.0] - 2026-11-11

### Added
- Settings › Monitoring can record temperature, each fan's speed and the target speed every 2 seconds, and export the recording as a CSV file to compare the fans' actual response with your curve.

### Changed
- Fan speeds now start at 0: below a strategy's start temperature, automatic mode stops the fans instead of holding them at the hardware's idle speed, and the manual slider can stop them too. Curves and the maximum-speed setting now span 0 to the hardware maximum, so the same settings run slightly slower than before.

### Fixed
- In automatic mode the fans no longer stay a few hundred RPM above the curve's lowest speed after cooling down.

## [2.3.3] - 2026-11-05

### Changed
- With more strategies than fit in the popover, the strategy picker is a compact menu showing the active strategy's name.
- Controls that move below their label in the popover now line up on the right with the other rows.

### Fixed
- Renaming a strategy no longer leaves its name clipped in the popover's strategy picker.

## [2.3.2] - 2026-11-05

### Changed
- Strategy curves always span 40°C to 100°C: the first and last points stay at those temperatures and only their speed can be changed. Saved curves keep running exactly as before.
- Curve editor: type exact values for the selected point, press Delete to remove it, or nudge it with the arrow keys (Shift for bigger steps).
- Schedule is now a list like the Clock app's alarms: each time shows its repeat, mode and strategy at a glance. Click a time to edit it.
- The strategy being edited is marked with a selection bar instead of an arrow.

### Fixed
- Opening Settings while its window is minimised or behind other windows brings it back to the front.

## [2.3.1] - 2026-11-04

2.3.0 was tagged but never published; 2.3.1 is the first release with these changes.

### Added
- Automatic mode follows a temperature-to-speed curve for each strategy. In Settings › Strategy, drag a point to reshape the curve (dragging past a neighbour pushes it along), double-click to add a point, fine-tune the selected point, and undo or redo edits.
- Create your own strategies next to Power Saving, Balanced and Performance, rename them, and delete the ones you no longer need. Built-in strategies can be restored to their shipped curves.
- Schedule: switch the fan mode and strategy at set times, every day, on weekdays or on weekends. A time missed while the Mac was asleep or FanFan was closed is applied at the next check.
- Thermal protection limit: above 85°C the fans may exceed your maximum speed, up to the share of the hardware maximum you choose.

### Changed
- Settings is a larger window with a sidebar: General, Monitoring & Alerts, Strategy, Schedule and About.
- Popover cards and the Settings and Quit buttons use macOS Liquid Glass.
- "Target Temp" in the popover is now "Ramp Start", the temperature where the fans begin to speed up.
- When there are more strategies than fit, the popover's strategy picker becomes a menu.

### Removed
- PID tuning and the Response setting. Automatic mode uses the strategy curves instead.

## [2.2.3] - 2026-11-03

### Fixed
- The Sensors page no longer shows a scroll bar when a mouse is connected or macOS is set to always show scroll bars.

## [2.2.2] - 2026-10-31

### Changed
- The Overview / Sensors switcher now sits alone at the top of the popover.
- Settings and Quit moved to the bottom bar as lighter icons; Settings uses a sliders icon.

## [2.2.1] - 2026-10-31

### Fixed
- Sliders and segmented controls no longer flash a lighter color while switching between Overview and Sensors.

## [2.2.0] - 2026-10-31

### Added
- Overview and Sensors now slide side by side: click the page switcher, or swipe left and right with two fingers on the trackpad.
- The page switcher uses a Liquid Glass thumb that follows your swipe, and the popover header shows the app icon.

### Changed
- Switching between Overview and Sensors no longer resizes the popover.
- The popover now appears immediately, without its open animation.

### Fixed
- The Response slider no longer flashes a lighter track every time the popover opens.

## [2.1.2] - 2026-10-31

### Security
- Update the development tooling dependency fast-uri to 3.1.9 to address URI parsing and normalization vulnerabilities. The fan-control application and helper behavior are unchanged.

## [2.1.1] - 2026-10-29

### Fixed
- Manual fan control no longer fails on Macs (such as M1 Max) whose firmware takes a moment to apply a fan-mode change.
- "Failed to restore auto mode" now clears on its own once the helper recovers, instead of staying until you switch modes.

## [2.1.0] - 2026-10-28

### Added
- Settings › Menu Bar › Icon Animation: keep the menu bar fan icon still, or spin it at 5, 10 or 15 fps.

### Changed
- The menu bar fan icon is now still by default. Spinning it costs CPU on every frame (about 7 % of one core at 10 fps versus under 0.5 % when still); turn it back on under Icon Animation.

## [2.0.1] - 2026-10-22

### Fixed
- The Response slider's track no longer occasionally turns near-black, hiding its notches, the first time the popover opens after launch.

## [2.0.0] - 2026-10-21

> **⚠️ Breaking upgrade.** Every bundle identifier changes from `com.hoobnn.*` to `com.ikuyu.*`. macOS treats FanFan 2.0 as a new app, so the fan-control helper and notification permission must be approved again. Scripts, MDM profiles or `launchctl` commands that use the old identifiers need updating.

### Changed
- **BREAKING:** The app is now `com.ikuyu.fanfan` (debug build `com.ikuyu.fanfan.debug`), and the helper's launchd label and XPC service are now `com.ikuyu.fanfan.helper`. Check the helper with `launchctl print system/com.ikuyu.fanfan.helper`.

### Upgrading from 1.x
- After updating, open the popover, click Install Helper and allow FanFan once more in System Settings › General › Login Items & Extensions. Fan control stays off until you do this.
- The 1.x helper (`com.hoobnn.fanfan.helper`) removes itself after the update. Your settings and Launch at Login carry over automatically.
- macOS asks once more for permission to show notifications.

## [1.8.1] - 2026-10-10

### Changed
- The product name is now written FanFan in the app, its menus and alerts, the installer volume and the website.

## [1.8.0] - 2026-10-09

### Added
- In-app updates through Sparkle. fanfan checks for new versions in the background and offers to install them and relaunch; Settings › About gains an Automatically Check for Updates switch, and Check now downloads and installs the update instead of opening the releases page. Updates are verified with an EdDSA signature.

### Removed
- The GitHub API version check and its "Update Available" alert, replaced by Sparkle.

## [1.7.0] - 2026-10-07

### Added
- Settings › Monitoring › Thermal Protection Limit: how far thermal protection may push the fans past your max speed, as a share of the hardware maximum (50–100 %).

### Changed
- Thermal protection now stops at 80 % of the hardware maximum by default, even at 95 °C, instead of running the fans at full speed. Set the limit to 100 % for the previous behaviour.

## [1.6.0] - 2026-10-06

### Added
- Each auto-mode strategy (Power Saving, Balanced, Performance) can now be retuned in Settings › Strategy Presets: target temperature, max speed and response, with a reset to the shipped values.

### Changed
- The strategy tiers moved up one step: Performance now uses the former Balanced values (60 °C, 65 % max speed), Balanced the former Power Saving values (75 °C, 35 %), and a new, quieter Power Saving runs at 80 °C with a 20 % ceiling. Existing settings keep their current values; the former Performance tier shows as Custom.

## [1.5.4] - 2026-10-02

### Fixed
- Updating the app no longer asks to install the helper again. The helper used to exit as soon as the old app was deleted, so launchd tried to relaunch it before the new copy existed and then stopped retrying. It now waits for the new binary before restarting.
- If an approved helper still stops responding, fanfan re-registers it once on its own instead of showing the install prompt. This also covers the update from 1.5.3, whose helper still has the old behaviour.

## [1.5.3] - 2026-10-02

### Fixed
- Avoid an extra application activation when opening the temperature panel from a high-temperature notification, which could make the panel flash and disappear. Panel presentation now waits until the notification callback and menu tracking finish.
- Preserve pending notification clicks during the initial focus handoff, while keeping normal dismissal and preventing a cancelled panel from reopening on later activation.

## [1.5.2] - 2026-10-02

### Fixed
- Remove the empty Settings scene that could leave an invisible, zero-size window keeping the app in the Dock. The Settings menu, keyboard shortcut and popover button now open the same usable settings window.
- Ignore zero-size visible windows when returning to menu-bar mode, while preserving Dock access to minimized settings windows. Settings no longer opens automatically on a windowless launch or reactivation; previously open settings can still be restored.

## [1.5.1] - 2026-10-01

### Fixed
- Clicking a high-temperature notification now opens the temperature panel and returns the app to menu-bar mode when no settings window is open, so dismissing an empty Dock icon no longer requires quitting fanfan. Repeated clicks keep the panel open, and clicks that launch the app wait for the panel to be ready.
- Segmented controls stay inside the controls card.

### Added
- Traditional Chinese, Japanese, Korean, German, French and Spanish localizations.

## [1.5.0] - 2026-09-29

### Changed
- The popover now sits on the system's Liquid Glass material instead of an opaque background, with translucent cards, glass header buttons and hierarchical text that stays legible on glass and follows Increase Contrast. On macOS 27 the Overview / Sensors switch uses the native tabs picker.
- Settings is a native grouped form. Custom PID gains only show their sliders once the override is switched on.
- Fine-grained sliders (rpm, target temperature, alert threshold, PID gains) no longer draw a dense row of tick marks; they still snap to the same steps.
- The quit button uses the power symbol, and the icon-only buttons have tooltips and VoiceOver labels.
- With Reduce Motion on, the popover fan and the menu bar icon stop spinning.


### Changed
- The fan-control helper is now registered through `SMAppService` and talks to the app over XPC instead of a Unix socket. Setting it up no longer asks for an administrator password: click Install Helper and allow fanfan once in System Settings › General › Login Items & Extensions. The helper runs from inside the app bundle, so app updates update it too, and deleting the app removes it.
- Only the fanfan app signed by its developer can send commands to the helper. Previously any process of an admin user could connect to the socket.
- Fans return to firmware control the moment the app quits or crashes, instead of after the 10-second lease. The lease still covers an app that hangs.

### Upgrading
- After updating, open the popover, click Install Helper and allow fanfan in Login Items & Extensions. The new helper removes the old one (`/Library/LaunchDaemons/com.hoobnn.fanfan.smcd.plist`, `/Library/PrivilegedHelperTools/fanfan-smcd`) by itself. Until then, fans stay under macOS control.

### Fixed
- The install script downloads the correct release archive again.

## [1.3.3] - 2026-09-29

### Fixed
- The Dock icon no longer sometimes stays behind after every window is closed. The app now re-checks once SwiftUI has finished tearing the window down, and also counts minimized windows, before dropping back to menu-bar-only.
- Quitting from the Dock icon's menu (or ⌘Q) while Settings is open no longer kills the fan controller. It now closes the windows and returns to the menu bar; use the popover's Quit button to exit. Logout, shutdown and scripted quits such as Homebrew upgrades still terminate normally.

## [1.3.2] - 2026-09-29

### Fixed
- The Dock icon no longer lingers after the settings window is closed. Opening Settings promoted the app to a regular Dock app and nothing demoted it again; it now returns to menu-bar-only once its last window closes.
- Displayed temperatures now track the real reading within about one refresh instead of lagging tens of seconds behind once load stops. The UI uses its own short median filter, separate from the smoothing that drives the fan loop, and rounds with hysteresis so a value sitting on a boundary no longer flickers. The overview and the sensor page now show the same number, and the high-temperature alert reports whole degrees.

### Changed
- Each sensor group is sorted hottest first and collapsed to four rows, with “Show all” to expand the rest.

## [1.3.1] - 2026-09-10

### Fixed
- High temperatures no longer repeatedly force manual mode back to automatic. Each alert or 90°C threshold triggers once per thermal episode, allowing an explicit return to manual; cooling more than 5°C below the threshold re-arms it. System control remains available, and the 90°C trigger still applies with optional mode switching disabled.

## [1.3.0] - 2026-09-07

### Fixed
- Automatic mode no longer runs above the configured maximum RPM while spinning down from a high-temperature spike. The post-ramp clamp capped on the hardware maximum instead of the active ceiling, so every intermediate step of the descent stayed over the user's limit — with a 3600 RPM ceiling falling back from full speed, 11 consecutive steps (~22 s) ran over it. Both clamps now share one helper so the rule cannot diverge again.

### Changed
- High-temperature protection now raises the ceiling smoothly instead of jumping straight to full speed. Below 85 °C the configured maximum is absolute; from 85 °C to 95 °C the ceiling eases toward the hardware maximum on a smoothstep curve, so protection buys the RPM the temperature actually calls for (on an M4 Pro, whose fans top out at 5777 RPM, a 3600 RPM ceiling reaches 4001 at 88 °C and 4689 at 90 °C, where it previously jumped straight to 5777). Only at 95 °C — close to where the SoC throttles — does the fan go to the hardware maximum and bypass the ramp. The status message now names the raised ceiling, so exceeding the setting is explainable rather than looking like the app ignoring it.

## [1.2.3] - 2026-09-07

### Fixed
- Automatic mode now steers on the real die temperature. CPU/GPU readings took the first SMC sensor that parsed, which on Apple Silicon is not the hot one — on an M4 Pro that read 60.8 °C against a true 80.0 °C under load, and 3.4 °C against a true 77.3 °C at idle, so the fan curve ran far below where it should have. The hottest live sensor is used instead, inactive sensors parked at exactly 40.00 °C are ignored, and the control loop now sees every discovered die sensor rather than the short display list.
- Switching control strategy no longer leaves "风扇设置未能生效" on screen for several seconds; the warning is cleared when the mode changes and is now driven by the actual apply result instead of matching an English message prefix.

## [1.2.2] - 2026-09-07

### Fixed
- Fans no longer stay stranded at a fixed RPM: clearing diagnostic mode now counts pending restores, and `Ftst` is marked engaged before the write so a firmware rejection cannot leave diagnostic mode set until reboot.
- `PING`/`RENEW` now allow 15 seconds, outlasting the 12-second unlock wait during which the single-threaded daemon refuses connections.
- Fan spin-down converges instead of stalling permanently when the remaining gap fell between 250 and 450 RPM, while the dead-band still suppresses pumping.
- The app no longer crashes on non-finite SMC readings, and concurrent access to the SMC connection and key cache is now serialized — previously this leaked a mach port and mutated a Dictionary from several threads.
- The chart keeps sampling while a slider is dragged or the sensor list is scrolled.
- The settings window no longer floats above every other app for the rest of the session.

## [1.2.1] - 2026-08-31

### Fixed
- Helper installation no longer restarts a freshly bootstrapped LaunchDaemon and trips launchd's minimum-runtime throttle, which previously caused a repeated “install helper” loop after upgrading.
- Helper readiness now uses a bounded 20-second retry window, serializes overlapping checks, and rejects stale results so a transient startup delay cannot overwrite a later successful installation.
- `PINGV2` remains responsive while the daemon restores firmware fan control; lease enforcement still runs immediately after each request and during idle polling.
- The one-line installer no longer asks Gatekeeper to assess a standalone Mach-O helper as if it were an app bundle, while retaining its strict Developer ID requirement check.
- Homebrew upgrades now wait for the previous app process to exit, verify the installed helper files, and require a valid versioned health response before reopening fanfan.

### Build
- Release builds now produce and verify a universal `arm64 + x86_64` main app and dSYM as well as a universal helper, fixing the arm64-only v1.2.0 application artifact.
- Public artifacts no longer carry test code-coverage instrumentation.

## [1.2.0] - 2026-08-31

### Security
- Privileged helper protocol v2 adds explicit health and lease-renewal commands. A 10-second daemon lease now restores firmware fan control after app crashes, stalled clients, failed writes, or daemon shutdown.
- Helper installation now shell-quotes bundle paths, stages files in root-owned locations, validates the signed helper and fixed LaunchDaemon plist, and installs under `/Library/PrivilegedHelperTools`.
- The one-line installer now uses a private temporary directory, verifies release checksums and Apple trust, and validates staged privileged files before bootstrap.

### Fixed
- Stale temperature telemetry now expires after 10 seconds and triggers firmware AUTO; a raw 90°C safety channel bypasses user RPM caps, hold windows, hysteresis, and ramp limits.
- SET/AUTO ordering now uses command generations and a serialized teardown barrier, so an older pending SET cannot re-enable manual control after sleep, System mode, or app exit.
- Wake notifications are coalesced, fanless retries are bounded, and Timer creation is synchronous, preventing duplicate or orphaned monitoring/control loops.
- Fan indices remain stable across partial reads, multi-fan unified ranges use their safe intersection, GPU-only overheating triggers alerts, and battery amperage conversion no longer risks integer traps.
- Monitoring interval and auto-switch settings take effect immediately; fanless/no-helper Macs retain temperature and sensor views.

### Build
- The bundled daemon is now a macOS 26.0 universal `arm64 + x86_64` binary, with release-time architecture, deployment-target, version, test, signature, and notarization checks.

## [1.1.2] - 2026-07-09

### Fixed
- **Fan control could appear installed but have no effect after installing the latest release.** macOS could preserve the quarantine attribute on the privileged `fanfan-smcd` LaunchDaemon binary and plist when installing from the downloaded app bundle, causing `launchd` to refuse the daemon with `Refusing to execute/trust quarantined program/file`. The installer and in-app helper repair flow now remove quarantine from the installed daemon files before bootstrapping the service.
- The helper status check no longer treats "files exist on disk" as enough. The UI now requires a live `PING` response from `/var/run/fanfan-smcd.sock`, so a quarantined or stale helper surfaces the repair flow instead of hiding behind a false installed state.

## [1.1.1] - 2026-06-10

### Fixed
- **The high-temperature notification never fired.** It observed the alert-threshold *setting* instead of the live temperature, so it could only trigger if the user dragged the threshold slider while already over temperature. It now follows the live CPU temperature, edge-triggered with a 5 °C re-arm hysteresis so a reading hovering at the alert line doesn't notify on every sample.

### Performance
- All six repeating timers (monitoring, auto control loop, battery, icon refresh, temperature history, fallback animation) now declare a timer tolerance, letting the kernel coalesce wakeups and cut idle CPU/power draw. Control loops measure real elapsed time, so the added jitter has no behavioral effect.
- Fanless Macs (e.g. MacBook Air) no longer re-probe `F0Ac` over IOKit on every 2 s tick; the zero-fan probe is throttled to once per 30 s and still self-heals after transient SMC failures.
- The status-bar title is deduplicated by rendered text — battery-power jitter no longer forces a status-item relayout when the displayed string is unchanged.
- The popover fan-blade animation is capped at 60 fps; on 120 Hz ProMotion panels this halves rotor redraw cost with no perceptible difference.

## [1.1.0] - 2026-05-27

### Added
- **Power-strategy presets.** A segmented picker above the automatic sliders offers Power Saving / Balanced / Performance / Custom; each preset carries its own target temperature, response notch, and RPM-span fraction. Power Saving suppresses the load-aware feedforward entirely. Hand-tuning any slider flips to Custom so no segment appears selected, and the choice persists across launches. SMC writes now dispatch on a serial background queue and coalesce pending targets, so the 2 s auto timer can no longer pile up requests during the ~8 s Ftst unlock window.

### Fixed
- **Apple Silicon (M3/M4) fan control now actually engages.** The daemon previously mistook firmware `0x82` rejections for success, so mode writes silently failed while the fan stayed system-locked. It now performs the Ftst unlock (write `Ftst=1`, wait up to 12 s for `thermalmonitord` to yield, retry `F<n>Md=1` until it sticks), probes mode-key casing (`F%dMd` vs `F%dmd`) at startup for M4/M5 portability, and clears `Ftst=0` when the last manual fan reverts to AUTO so firmware can idle fans back to 0 RPM. The socket receive timeout was raised from 250 ms to 15 s to cover the unlock window.
- Fans could stay stuck at their last manual RPM after quitting the app. `applicationWillTerminate` now hands control back to firmware before monitoring stops.

## [1.0.9] - 2026-05-21

### Changed
- Automatic fan control no longer "pumps" (audible loud→soft→loud cycling). Three compounding causes were addressed: the raw SMC temperature, which jitters several °C between samples, is now smoothed through an EMA before it reaches the PID loop, the trend label, and the load-aware boost; the RPM dead-band and slew rate are now asymmetric (spin up readily at 200 RPM / 800 RPM-per-cycle, glide down reluctantly at 450 RPM / 250 RPM-per-cycle) and the minimum hold grew from 3 s to 8 s, with only large spin-ups allowed to break it; and the default derivative gain dropped from `Kp × 3.0` to `Kp × 2.0`, since the filtered input no longer needs a large gain to fight sensor noise (a large one was amplifying it). Net effect: fans hold a steady speed instead of chasing temperature transients, at the cost of slightly slower, gentler spin-down after load drops.

## [1.0.8] - 2026-05-21

### Fixed
- Automatic fan control could silently stop after the app sat in the background (e.g. lid closed or no foreground window). As an `.accessory` menu-bar app, macOS App Nap froze the monitoring and fan-control `Timer`s, so scheduling never resumed on wake until the user reopened the menu bar. The app now holds a `userInitiatedAllowingIdleSystemSleep` activity token for the lifetime of the process, keeping the timers alive while still letting the system sleep normally (closing the lid still saves power).

## [1.0.7] - 2026-05-16

### Fixed
- Automatic mode could leave the fan stuck on firmware control after `restoreAutomaticControl()` handed it back (e.g. after screen sleep). `lastAppliedSpeed` stayed pinned at the previous saturated value, so when the next PID cycle saturated to the same ceiling the hysteresis check saw `diff == 0` and skipped the write. Re-engagement now re-seeds `lastAppliedSpeed` from the fan's real RPM, matching `startAutoControl()`'s seeding strategy.

### Performance
- `FanControlViewModel` now publishes `maxTemperature`, `ssdTemperature`, and `batterySensorTemperature` as cached `@Published` properties driven by Combine, so the popover and status-bar icon stop running `allSensors.first(where:)` and `max(cpu, gpu)` on every render pass.
- `FanBladeView` short-circuits the `TimelineView(.animation)` subtree when `visualRps == 0`, so an idle blade no longer redraws each vsync. The per-blade `BladeShape` was also collapsed into a single `FanRotorShape`, halving SwiftUI subview count.

## [1.0.6] - 2026-05-16

### Added
- Tag-triggered GitHub Actions workflow now auto-syncs the Homebrew tap (`hoobnn/tap`) on every `v*` release, so `brew upgrade fanfan` picks up new versions without manual cask edits.

### Changed
- Reverted the Simplified Chinese locale directory back to `zh-Hans.lproj` and restored `knownRegions` to `"zh-Hans"` (undoes the rename from 1.0.4).

## [1.0.5] - 2026-05-16

### Fixed
- Fan blade rotation no longer stutters at low RPM. The previous fixed 30 fps schedule drifted against the display vsync (60 / 120 Hz), producing visibly uneven angle steps; rotation now runs off `TimelineView(.animation)` while the static accent bloom and inner dot stay outside the timeline subtree, keeping per-frame work bounded.
- `scripts/install.sh` permission and cleanup issues.

## [1.0.4] - 2026-05-15

### Added
- Settings now includes an **About** section with the installed version/build and a **Check for Updates** button that queries the GitHub Releases API and offers a one-click download if a newer version is available.

### Changed
- Renamed the Simplified Chinese locale directory from `zh-Hans.lproj` to `zh.lproj` and updated `knownRegions` accordingly.

## [1.0.3] - 2026-05-15

### Performance
- Tiered `SystemMonitor` polling: fast tier (CPU/GPU temp + fan RPM) still runs every tick, while the full sensor scan now runs at most every `max(6 s, interval × 3)`, cutting IOKit traffic on Macs with rich SMC catalogues.
- Cache per-fan `Mn` / `Mx` SMC limits once per fan-count instead of re-reading them every tick; caching only commits once every read succeeds so transient startup / wake-from-sleep failures still self-heal.
- `ControlsCard` now consumes a value-typed `ControlsSnapshot` and conforms to `Equatable`, letting SwiftUI skip body re-evaluation on unrelated `@Published` ticks (e.g. 2 s temperature updates) and cancel pending debounced slider writes on `.onDisappear`.
- Cap the rotating fan blade animation to 30 fps (down from display-refresh rate) and lift the static accent bloom + inner dot out of `TimelineView` so they stop re-evaluating every frame.

## [1.0.2] - 2026-05-15

### Performance
- Halved menu-bar icon animation CPU cost: lowered frame rate from 30 fps to 15 fps, skips `setImage:` calls when the quantized rotation slot is unchanged, and switched to template image mode so WindowServer handles tinting centrally.

## [1.0.1] - 2026-05-15

### Added
- App now appears in Launchpad (`LSUIElement` set to `NO`); Dock icon is hidden immediately in `applicationWillFinishLaunching` to minimize the brief flash.

### Fixed
- Eliminated ~40% idle main-thread CPU caused by `FanBladeView`'s `TimelineView(.animation)` ticking at display-refresh rate while the popover was closed. The `NSHostingController` is now mounted on popover open and torn down on close.

## [1.0.0] - 2026-05-15

First public release. Runs on macOS 26+, Apple Silicon and Intel.

### Added
- Real-time CPU/GPU temperature monitoring via IOKit / SMC.
- Three control modes: Manual, Automatic, System.
- Automatic controller with rolling history, ±200 RPM hysteresis, and four presets (Silent / Balanced / Performance / Custom).
- Per-fan independent RPM control on multi-fan machines; graceful no-fan fallback on fanless models.
- Status bar display modes (temperature / power / fan % / icon) and configurable high-temp alert.
- Launch at Login via `ServiceManagement`; English and Simplified Chinese localization.

### Security
- Privileged SMC writes isolated to a minimal C LaunchDaemon (`com.hoobnn.fanfan.smcd`); the app itself runs unprivileged.
- Daemon socket exposes only three commands: `PING`, `SET`, `AUTO`.
- Releases are Developer ID signed and notarized.

[1.0.7]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.7
[1.0.6]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.6
[1.0.5]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.5
[1.0.4]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.4
[1.0.3]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.3
[1.0.2]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.2
[1.0.1]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.1
[1.0.0]: https://github.com/hoobnn/fanfan/releases/tag/v1.0.0
