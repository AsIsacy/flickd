# flickd

English | [简体中文](README.zh-CN.md)

An ultra-lightweight, native macOS Swift utility (`LSUIElement`, zero Dock icon, `0.0%` idle CPU) with an optional pure-AppKit menu bar icon (and `--headless` mode) that replaces BetterTouchTool for two everyday input needs:

1. **Per-app 3-finger trackpad swipes** (pre-configured for **Google Chrome** and **Safari**):
   - 3-finger swipe right → `⇧⌘[` (Previous tab)
   - 3-finger swipe left → `⇧⌘]` (Next tab)
   - 3-finger swipe up → `⌘T` (New tab)
   - 3-finger swipe down → `⌘W` (Close tab)
2. **Independent external mouse scroll reversal**: Reverses vertical scrolling only for discrete scroll-wheel mice (`scrollWheelEventIsContinuous == 0`), leaving Apple Trackpad and Magic Mouse natural scrolling untouched.

## Why `flickd`?

- **Pure native AppKit & tiny footprint**: Compiled native Swift binary with zero Electron, zero SwiftUI windows, and zero helper subprocesses.
- **No accidental browser back/forward triggers**: Coordinates `MultitouchSupport` finger tracking with a `CGEventTap` scroll filter (45 ms landing-skew holdback, `kCGScrollPhaseCancelled` cancellation, and post-lift momentum suppression) so 3-finger Chrome tab switching never triggers 2-finger Back/Forward navigation, while normal 2-finger swipes stay intact. See [docs/gesture-conflict-research.md](docs/gesture-conflict-research.md).
- **Menu bar UI or headless**: Pure AppKit `NSStatusItem` menu (localized in English and Simplified Chinese) with status/trackpad count, quick toggles, `SMAppService` Launch at Login, config/log shortcuts, and **Hide Menu Bar Icon** (re-opening `Flickd.app` restores the icon; or pass `--headless` for background-only operation).
- **Resilient device & session recovery**: IOKit `AppleMultitouchDevice` hotplug monitoring, sleep/wake & display-wake re-attachment, `CGEventTap` mach-port self-healing, and `SIGHUP` hot config reload.

## Requirements

- macOS 13.0+ (Apple Silicon or Intel)
- Xcode Command Line Tools (`swiftc`) if building from source
- System Settings → **Trackpad → More Gestures**: set Mission Control / Swipe between full-screen apps to **4 fingers** (or off) so 3-finger swipes are free.

## Install & Usage

### Option 1: Prebuilt Universal Release (Apple Silicon & Intel)

```bash
curl -fsSL https://raw.githubusercontent.com/AsIsacy/flickd/main/install.sh | bash
```

Or download `Flickd-v*-macos-universal.zip` from [GitHub Releases](https://github.com/AsIsacy/flickd/releases), unzip, and run `./install.sh` (or drag `Flickd.app` into `/Applications`).

> **Note:** Prebuilt releases are ad-hoc signed (no paid Apple Developer ID). `install.sh` automatically clears the macOS quarantine attribute (`xattr -dr com.apple.quarantine /Applications/Flickd.app`) and migrates any legacy `~/Applications/Flickd.app` / LaunchAgent installation while preserving `~/.config/flickd/config.json`.

To uninstall:

```bash
curl -fsSL https://raw.githubusercontent.com/AsIsacy/flickd/main/install.sh | bash -s -- --uninstall
```

### Option 2: Build from Source

```bash
git clone https://github.com/AsIsacy/flickd.git && cd flickd
make test       # Run automated unit & gesture-conflict simulation tests
make install    # Build, package /Applications/Flickd.app, codesign, migrate legacy files, and launch
make status     # Check running process and memory usage
make reload     # Hot-reload ~/.config/flickd/config.json (sends SIGHUP)
make restart    # Restart /Applications/Flickd.app
make logs       # View ~/Library/Logs/flickd.log
make uninstall  # Quit and remove /Applications/Flickd.app (preserves config.json)
```

### Grant Accessibility Permission & Launch at Login

1. On first GUI launch, `Flickd.app` automatically calls `AXIsProcessTrustedWithOptions` so macOS prompts and pre-populates **Flickd** in **System Settings → Privacy & Security → Accessibility**.
2. If permission has not been granted yet, the menu bar icon highlights with a warning badge and clicking the top menu item opens Accessibility settings directly. `flickd` activates automatically within 3 seconds once granted—no restart required.
3. Toggle **Launch at Login** directly from the menu bar (powered by macOS `SMAppService.mainApp`).

### CLI Flags (Headless / Debug / Custom Config)

```text
/Applications/Flickd.app/Contents/MacOS/flickd [--headless] [--debug] [--prompt-accessibility] [--config <path>] [--unregister-login-item] [--help]
```

- `--headless`: run in the background without creating a menu bar icon (single-instance protection still applies; opening `/Applications/Flickd.app` later promotes it to show the menu bar icon).
- `-d, --debug`: enable verbose debug logs in `~/Library/Logs/flickd.log`.
- `--prompt-accessibility`: prompt for Accessibility permission even in `--headless` mode.
- `-c, --config <path>`: load/save configuration from a custom JSON path.
- `--unregister-login-item`: unregister the `SMAppService` Launch at Login item and exit (used automatically during uninstall).

## Configuration

Edit `~/.config/flickd/config.json` (or click **Open Config…** in the menu bar) and run `make reload` (or click **Reload Config**):

```json
{
  "gesturesEnabled": true,
  "reverseMouseScroll": true,
  "reverseMouseHorizontalScroll": false,
  "swipeFingers": 3,
  "swipeThreshold": 0.05,
  "axisDominance": 1.6,
  "maxSwipeDuration": 0.75,
  "suppressScrollDuringSwipe": true,
  "landingSkewWindow": 0.045,
  "postSwipeCooldown": 0.20,
  "apps": {
    "com.google.Chrome": {
      "left":  { "key": "]", "modifiers": ["cmd", "shift"] },
      "right": { "key": "[", "modifiers": ["cmd", "shift"] },
      "up":    { "key": "t", "modifiers": ["cmd"] },
      "down":  { "key": "w", "modifiers": ["cmd"] }
    },
    "com.apple.Safari": {
      "left":  { "key": "]", "modifiers": ["cmd", "shift"] },
      "right": { "key": "[", "modifiers": ["cmd", "shift"] },
      "up":    { "key": "t", "modifiers": ["cmd"] },
      "down":  { "key": "w", "modifiers": ["cmd"] }
    }
  }
}
```

| Option | Default | Description |
|---|---:|---|
| `gesturesEnabled` | `true` | Master toggle for trackpad swipe gestures |
| `reverseMouseScroll` | `true` | Reverse vertical scrolling for non-continuous external mice |
| `reverseMouseHorizontalScroll` | `false` | Reverse horizontal scrolling for external mice |
| `swipeFingers` | `3` | Number of fingers for swipe gestures (`2`–`5`) |
| `swipeThreshold` | `0.05` | Normalized trackpad distance (`0.0`–`1.0`); lower is more sensitive |
| `axisDominance` | `1.6` | Minimum primary-to-secondary axis ratio to prevent diagonal misfires |
| `maxSwipeDuration` | `0.75` | Max seconds from touch start to trigger; prevents slow drift misfires |
| `suppressScrollDuringSwipe` | `true` | Suppresses leaking 2-finger browser scroll navigation during 3+ finger swipes |
| `landingSkewWindow` | `0.045` | Seconds to hold initial continuous scroll events for 3rd-finger landing skew |
| `postSwipeCooldown` | `0.20` | Seconds after multi-finger liftoff to suppress trailing/inertial scroll events |
| `apps` | Chrome & Safari | Map of macOS `CFBundleIdentifier` → `left` / `right` / `up` / `down` shortcuts |

## License

[MIT](LICENSE)
