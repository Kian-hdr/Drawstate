<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/README_Wordmark_Dark.svg">
    <img src="docs/assets/README_Wordmark_Light.svg" width="176" height="42" alt="Drawstate">
  </picture>
</p>

<p align="center">Live power and battery telemetry in your Mac’s menu bar.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Resources/AppIconAppearances/AppIcon-Dark-1024.png">
    <source media="(prefers-color-scheme: light)" srcset="Resources/AppIconAppearances/AppIcon-Light-1024.png">
    <img src="Resources/AppIconAppearances/AppIcon-Light-1024.png" width="96" alt="Drawstate macOS app icon">
  </picture>
</p>

<p align="center">
<a href="https://github.com/Kian-hdr/Drawstate/releases/download/v1.1.3/Drawstate-1.1.3.dmg"><img src="docs/assets/downloads/download_1.svg" width="240" height="48" alt="Download for macOS"></a>
</p>

<p align="center"><a href="https://github.com/Kian-hdr/Drawstate/releases/download/v1.1.3/Drawstate-1.1.3.dmg">DMG · v1.1.3 · Apple Silicon and Intel · macOS 14 or later</a></p>

<p align="center"><a href="#install">Install with Homebrew</a> · <a href="https://github.com/Kian-hdr/Drawstate/releases/tag/v1.1.3">Release notes</a></p>

## Screenshots

<p align="center"><img src="docs/assets/screenshots/Overview.png" width="396" alt="Drawstate overview with the power-balance estimate for Mac draw, power flow, fully charged battery, net and individual USB-C wattage, voltage and current, the charge-limit slider, and the compact Power Details card"></p>
<p align="center"><img src="docs/assets/screenshots/Settings.png" width="590" alt="Drawstate Settings About pane with the app icon, version, edition, Check for Updates, and credits"></p>

Overview uses sample telemetry rendered by the native app interface.

Drawstate is a native, open-source macOS menu-bar utility for live power and battery telemetry. It shows how much power your Mac is receiving or consuming, battery percentage, power flow, and estimated time until full or empty.

Created by **Kian Konrad**, the primary developer, and released under the [MIT License](LICENSE).

## Highlights

- Live signed wattage in the menu bar with optional smoothing of changing readings
- Battery percentage inside a level-aware battery icon
- Time until full or empty with an early estimate from the first usable reading and small hour/minute units in the menu bar
- Consistent adapter input, estimated total Mac draw including connected devices, and battery charge or supply flow
- Compact Power Details card with battery voltage, current, adapter rating, and cycle count
- Battery percentage and health
- Signed software update checks in Drawstate Direct
- Conditional telemetry for compatible USB HID/UPS power banks, including remaining charge, output, and estimates
- Native Command-drag menu-bar positioning
- Native adaptive app icon with Default, Dark, and Monochrome appearances
- Separate Settings window with native Liquid Glass tabs on macOS 26 and later
- Ports card with measured USB-C output and input from the active USB-C or MagSafe charger, including voltage and current when available
- Optional Thunderbolt dock-only charge limits in Drawstate Direct
- Optional start at login through the standard macOS login-item service
- Local power telemetry without an account, cloud service, administrator access, or analytics

See [the complete feature guide](docs/FEATURES.md).

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon or Intel Mac

Some measurements depend on what a particular Mac and charger expose. Drawstate Direct can use fast, read-only Apple Silicon power sensors to supplement system telemetry. Drawstate updates the power source immediately and displays loading feedback while the first usable electrical readings settle, including during USB-C power negotiation. Unavailable measurements appear as `—`.

## Install

The downloadable edition is **Drawstate Direct**. It preserves every Drawstate feature, including the optional experimental charge-limit controls. See the [edition comparison](docs/EDITIONS.md) for the separately packaged App Store build.

### Drawstate Direct from GitHub Releases

Download the latest notarized `Drawstate-VERSION.dmg` from [GitHub Releases](https://github.com/Kian-hdr/Drawstate/releases), open it, and drag `Drawstate.app` to Applications.

Direct downloads are Developer ID signed and notarized. Each release includes SHA-256 checksums.

### Drawstate Direct with Homebrew

Use the official [Drawstate Homebrew tap](https://github.com/Kian-hdr/homebrew-drawstate):

```sh
brew tap Kian-hdr/drawstate
brew install --cask drawstate
```

Upgrade or uninstall with:

```sh
brew upgrade --cask drawstate
brew uninstall --cask drawstate
```

The Homebrew cask installs the same signed and notarized Drawstate Direct application as GitHub Releases.

### Build from source

Install Xcode, then run:

```sh
git clone https://github.com/Kian-hdr/Drawstate.git
cd Drawstate
swift test
./Scripts/package-app.sh release
open build/Drawstate.app
```

The local package script uses ad-hoc signing unless `DRAWSTATE_SIGNING_IDENTITY` is provided. Ad-hoc builds are for development and may require local Gatekeeper approval.

## Using Drawstate

Launch Drawstate and click its battery item in the menu bar. The overview panel shows live system, adapter, and battery flow. Click **Settings** in the menu-bar popover to open the standalone Settings window and choose which icons, metrics, and cards appear.

In the menu bar, positive wattage shows incoming adapter power, and negative wattage shows power supplied by the battery. In the Ports card, positive wattage means power enters the Mac and negative wattage means power leaves it. When available, **Mac draw** estimates total draw including connected devices from incoming DC power and signed battery flow. The estimated wall input includes charger losses and can differ from the incoming DC reading. Readings are estimates from system telemetry and can differ from an external power meter.

You can enable or disable display smoothing in Settings. With smoothing enabled, Drawstate rejects isolated spikes, uses a short-term adaptive average for sustained changes, and avoids showing unstable values while a new power source negotiates.

### Compatible power banks

When a connected USB-C power bank publishes standard macOS UPS telemetry, Drawstate adds a compact **Power Bank** card near the bottom of the overview. It can show the reported device name, remaining percentage, charge state, voltage, current, output wattage, time until empty, and an estimated remaining percentage when the Mac reaches its charge target. Calculated values are labeled **Est.**

Most power banks expose power delivery but do not expose battery telemetry to macOS. Drawstate does not guess in that case: the existing interface remains unchanged, and no placeholder or menu-bar item appears. Compatible HID/UPS data and USB identity are read locally through public IOPowerSources and IOKit USB interfaces.

### Charge limits and editions

Drawstate Direct displays and can optionally change the system charge limit through an experimental on-device control under **Settings > General > Allow charge-limit changes**. The slider supports 80% through 100% in 5% steps. Turn on **Limit only on Thunderbolt Dock** to use that limit with a recognized dock and allow up to 100% on other chargers. Drawstate verifies writes through the local macOS Smart Charge service. Availability depends on macOS and hardware.

The Mac App Store edition is sandboxed and preserves Drawstate's read-only live wattage and power-flow telemetry, but contains no undocumented charge-limit writer, Swift bridge, or experimental control. Its compact Battery Settings card shows the current energy mode and provides **Open Battery Settings**. Its Settings view links to the Privacy Policy.

See [Drawstate editions](docs/EDITIONS.md) for the complete comparison.

## Privacy

Power telemetry stays on the Mac. Drawstate Direct checks GitHub for signed app updates, and users can disable automatic checks in Settings. Read the full [privacy statement](PRIVACY.md) and bundled privacy manifest.

## Set up with your AI agent

**[Copy the setup prompt into your agent's chat](SETUP-PROMPT.md).** No placeholders
need editing. Use an agent with access to your Mac; it will check compatibility,
download and verify the installer, preserve existing settings, and guide any
permissions or configuration you need to complete yourself.

The setup prompt checks the latest published release and Homebrew cask before
installation, and offers the documented source-build route when needed.

## Documentation

- [Features](docs/FEATURES.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Building and releasing](docs/RELEASING.md)
- [Drawstate editions](docs/EDITIONS.md)
- [Mac App Store release procedure](docs/APP-STORE-RELEASE.md)
- [App Review notes](docs/APP-REVIEW-NOTES.md)
- [Mac App Store metadata](docs/APP-STORE-METADATA.md)
- [App icon design](docs/APP-ICON.md)
- [Contributing](CONTRIBUTING.md)
- [Support](SUPPORT.md)
- [Security policy](SECURITY.md)
- [Uninstall](UNINSTALL.md)
- [Changelog](CHANGELOG.md)
- [Acknowledgments](ACKNOWLEDGMENTS.md)

## Development

```sh
swift test
DRAWSTATE_APP_STORE=1 swift test -Xswiftc -DAPP_STORE
./Scripts/validate-editions.sh
codesign --verify --deep --strict --verbose=2 build/Drawstate.app
```

AI coding tools should read [AGENTS.md](AGENTS.md) before modifying the project. It documents the status-item lifecycle, telemetry semantics, preferences, installation paths, and required validation.

## Acknowledgments

**Leon Fischer-Appelt** provided the original idea that inspired the development of Drawstate. **Kian Konrad** is the creator and primary developer.

## License

Drawstate is available under the [MIT License](LICENSE).
