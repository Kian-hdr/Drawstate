# Features

## Menu bar

- Battery percentage inside an Apple-style level-aware battery outline, or the original icon style
- Signed live wattage: positive while receiving adapter power and negative while drawing from the battery
- Time until full or empty from macOS or the first usable local telemetry, with smoothing as more samples arrive
- Compact formatting with small, raised hour and minute units and optional temporary-state hiding
- Native Command-drag positioning

Every menu element can be changed independently in the standalone Settings window. macOS 26 and later show native Liquid Glass tabs.

## Details panel

- Estimated wall input, adapter contribution, total Mac load, and battery flow
- Battery percentage, health, voltage, current, and cycle count
- Adapter capability
- Charging, paused, full, battery, and unavailable states
- Current macOS energy mode and charge-limit reading
- Connected USB-C and MagSafe ports in Drawstate Direct, with watts, voltage, and current when macOS reports them
- A conditional Power Bank card for compatible USB HID/UPS devices that report usable telemetry

Mac draw estimates total power consumed by the Mac and connected devices. On battery, the available battery supply determines total draw and matches the headline wattage magnitude. With external power, the headline shows incoming adapter power, and Drawstate calculates Mac draw by subtracting signed battery charging power when both readings are available. Supplemental battery discharge adds to the adapter input. USB output is itemized in Ports and is included in total Mac draw. The Mac draw tooltip explains the balance-derived estimate; separately measured and last-measured system readings are labeled when a balance is unavailable.

The Power Bank card can show the reported name/model, remaining percentage, charging state, voltage, current, output wattage, time until empty, and the estimated power-bank percentage at the Mac's charge target. Calculated values are explicitly labeled as estimates. Unsupported and disconnected devices produce no card, placeholder, or menu-bar content.

Unavailable hardware telemetry is shown as `—`, never as a fabricated zero.

## Experimental charge-limit control

Users may opt in under **Settings > General > Allow charge-limit changes**. It supports 80%, 85%, 90%, 95%, and 100% on compatible macOS versions. Drawstate verifies every requested change. This feature uses an undocumented local macOS service and may stop working after an update. It does not use administrator access or raw SMC writes.

## Release specifications

| Area | Drawstate Direct |
| --- | --- |
| Minimum system | macOS 14 Sonoma |
| Architecture | Universal app containing Apple Silicon and Intel slices |
| Settings appearance | Native Liquid Glass tabs on macOS 26 and later |
| Runtime | macOS estimate when available; a labeled early estimate when usable local power data arrives first |
| Ports | USB-C outputs use firmware port numbers. The verified active USB-C or MagSafe input shows measured system draw. A plus sign means power enters the Mac and a minus sign means power leaves it. Missing measurements stay omitted and unchanged output readings expire after 90 seconds. |
| Dock-only charging | Optional; applies the selected charge limit on a recognized Thunderbolt dock and allows up to 100% on other chargers |
| Distribution | Developer ID signed and notarized macOS DMG and ZIP |
| Data | Local telemetry, with no account, analytics, or cloud service |
