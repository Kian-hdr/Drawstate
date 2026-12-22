# Changelog

All notable changes will be documented here.

## 1.1.3 - 2026-12-22

- Detect power-source changes immediately and show loading feedback while electrical readings settle, including USB-C negotiation.
- Reject isolated power spikes, smooth sustained changes with a bounded adaptive average, and avoid over-weighting rapid retries.
- Use incoming adapter DC draw consistently in the header, power-input card, and selected input-port readings.
- Estimate total Mac draw from the measured power balance when available, including connected loads, battery charging, and supplemental battery power. Explain the calculation in the Mac draw tooltip and retain the independent raw sensor measurements.
- Keep a single dim battery-flow arrow when no active battery power flow is measured.
- Use the authentic native dark icon in About and the README, with a muted slate-silver appearance in light mode.

## 1.1.2 - 2026-12-21

- Present battery voltage, current, adapter rating, and cycle count in a compact Power Details card.
- Validate power measurements and estimates during source transitions, using credible readings immediately when available.
- Keep the loading indicator visible for unresolved charging measurements while presenting independent values as soon as available.
- Use validated, read-only live Apple silicon power sensors in the Direct edition, with the existing telemetry sources as a fallback.
- Restore input-port voltage and current details, keep port cards evenly sized, and smooth the displayed power readings consistently with a bounded short-term average that resets immediately at source changes.
- Release the native popover and its view hierarchy after closing to reduce retained memory.
- Move telemetry polling off the UI thread, coalesce refreshes, avoid redundant menu-bar redraws, and release the dashboard when closed.
- Simplify Quit with a power symbol and add hover feedback to both footer controls.
- Add signed updates through Sparkle to Drawstate Direct, with automatic discovery and user-confirmed installation.

## 1.1.1 - 2026-12-19

- Show one signed net power value in the Ports header, with individual port readings below.
- Recover time estimates sooner after connecting or disconnecting power using current battery-driver capacity data and faster, bounded transition retries.
- Use Apple’s standard System Dark icon background while preserving the gauge, lightning bolt, and battery artwork.

## 1.1.0 - 2026-12-15

- Show three animated loading dots beside the battery while Drawstate waits for a runtime estimate.
- Refresh more frequently after plugging in or unplugging. Use a valid battery-driver estimate while the public macOS estimate is pending.
- Show a pause icon when charging is paused and simplify Electrical Details.
- Show the light or dark Drawstate icon and the app version in Settings → About.

## 1.0.17 - 2026-12-13

- Open Settings in a separate window with native Liquid Glass tabs on macOS 26 and later.
- Show an early battery runtime estimate from the first usable reading and use smaller hour and minute units in the menu bar.
- Show connected ports in Drawstate Direct with separate incoming and outgoing readings, including MagSafe input.
- Stabilize charge-limit selection and add the optional Thunderbolt dock-only rule.
- Improve menu-bar power status and dashboard anchoring.

## 1.0.2 - 2026-09-23

- Added an in-app Privacy Policy link to the Mac App Store edition.
- Kept the Store edition focused on read-only battery information and removed its alternate-edition installation page.
- Prepared separate, controlled Mac App Store and direct-download release workflows.

## 1.0.1 - 2026-08-17

- Added a separately sandboxed Mac App Store build using the `APP_STORE` compile condition.
- Excluded undocumented charge-limit writing, its Swift bridge, and `pmset` execution from the Store executable; retained read-only AppleSmartBattery IORegistry telemetry for power-flow display.
- Added the Store Battery Settings shortcut, Drawstate Direct information card, edition validation, App Review notes, and Store signing and upload documentation.
- Kept Drawstate Direct as the unchanged GitHub Releases and Homebrew edition with its experimental charge-limit controls.
- Removed the duplicate primary-developer row from About so the creator credit appears once.
- Added in-app and repository acknowledgments crediting Leon Fischer-Appelt for the original idea while retaining Kian Konrad as creator and primary developer.
- Refactored the app entry point, status-item lifecycle, dashboard, settings, icon rendering, layout, notifications, and credits into focused source files.
- Added secure local notarization through a `notarytool` Keychain profile and isolated release staging to prevent File Provider metadata from invalidating signatures.
- Prepared Drawstate for public open-source development.
- Added universal Apple Silicon and Intel release builds.
- Added Developer ID notarization automation and a privacy manifest.
- Replaced the custom persistent LaunchAgent with the standard macOS login-item service.
- Made undocumented charge-limit control explicitly experimental for new users.
