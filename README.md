# PerAppMiddleDrag

**Per-application three-finger middle-click and middle-drag for macOS (Apple Silicon).**

Leave your native macOS trackpad gestures—especially three-finger Mission Control and desktop switching—completely untouched everywhere except the apps you explicitly allowlist.

> Derived from the MIT-licensed [MiddleDrag](https://github.com/NullPointerDepressiveDisorder/MiddleDrag) by NullPointerDepressiveDisorder.

## Features

- **Per-application allowlist** — Starts empty in allowlist mode (all native gestures untouched until you add apps). Add or remove apps directly from the menu bar:
  - **Add Running App…** (lazily populated when opened — zero background polling)
  - **Add Application…** (pick any `.app` bundle)
  - **Per-app cursor lock** (`Lock Cursor During Drag`) — keep the visible pointer anchored during three-finger drags for camera orbit / map panning apps, or leave unlocked for regular cursor movement
  - **Restrict to Allowed Apps** toggle (switch between allowlist mode and global mode anytime)
- **Live Sensitivity & Smoothing sliders** — Tune drag speed (`0.10x`–`3.00x`) and smoothing (`0%`–`75%`) directly in the menu bar with physical trackpad aspect-ratio scaling and continuous sub-pixel accumulation.
- **Conflicting gesture suppression inside allowed apps** — Suppresses 3-finger Mission Control / App Exposé / Spaces swipes and accidental 2-finger scroll-zoom bursts during 3-finger drags while leaving 2-finger scrolling and 4-finger gestures working normally.
- **Works with apps that have no `CFBundleIdentifier`** — Many games (such as Steam/Paradox titles) ship with an empty `CFBundleIdentifier` in `Info.plist`. PerAppMiddleDrag automatically falls back to matching the app's executable/bundle name.
- **Native gestures untouched outside allowed apps** — Outside permitted apps, the `CGEventTap` is disabled and multitouch callbacks return immediately with zero allocations, zero syscalls, and zero queue dispatches.
- **Zero-polling focus detection** — Uses `NSWorkspace.didActivateApplicationNotification` and `didDeactivateApplicationNotification`.
- **Safe button release on app switch** — Atomically re-associates the cursor, clears gesture state, and emits `MIDDLE_UP` synchronously if a synthetic drag was held when switching away.
- **Guided Accessibility permission prompt** — Shows a clear setup dialog on launch (and a **Grant Accessibility Permission…** menu item) that jumps straight to **System Settings → Privacy & Security → Accessibility**, then auto-relaunches once granted.
- **Never modifies global trackpad settings** — Auto-prompting to alter macOS gesture settings is disabled while allowlist mode is active.
- **Lightweight (~1 MB)** — Built without optional Sentry/Sparkle frameworks (also ensures no upstream auto-updater overwrites this build).

## Requirements

- macOS 15.0 (Sequoia) or later
- Apple Silicon (`arm64`)
- Built-in trackpad or Magic Trackpad
- Accessibility permission (prompted automatically on launch)

## Install

### Homebrew (recommended)

```bash
brew install --cask joeyxmonkey/tap/perappmiddledrag
```

Since this is a free, open-source project without a $99/year Apple Developer ID certificate, it is ad-hoc signed rather than notarized. After installing, clear macOS's quarantine flag once:

```bash
xattr -cr /Applications/PerAppMiddleDrag.app
```

Then open **PerAppMiddleDrag** from Applications (or Spotlight) and follow the prompt to grant Accessibility permission.

### Manual download

1. Download `PerAppMiddleDrag-1.0.0-arm64.zip` from [Releases](https://github.com/joeyxmonkey/PerAppMiddleDrag/releases).
2. Unzip and move `PerAppMiddleDrag.app` to `/Applications/`.
3. Remove the quarantine attribute (because it is ad-hoc signed, not notarized):
   ```bash
   xattr -cr /Applications/PerAppMiddleDrag.app
   ```
4. Launch `PerAppMiddleDrag.app` and enable it in **System Settings → Privacy & Security → Accessibility** when prompted.

### Build from source (Command Line Tools only — no Xcode required)

```bash
git clone https://github.com/joeyxmonkey/PerAppMiddleDrag.git
cd PerAppMiddleDrag
./build-standalone.sh --test     # Run verification suite
./build-standalone.sh --install  # Build Release arm64 bundle & install to /Applications
```

## Usage

1. Click the hand icon in your menu bar.
2. Open **Application Allowlist**.
3. Choose **Add Running App…** or **Add Application…** to permit apps for three-finger middle-click and middle-drag.
4. Outside permitted apps, all native macOS trackpad gestures (three-finger Mission Control, desktop switching, etc.) work identically to before.
5. Want a completely clean menu bar? Click **Hide Menu Bar Icon** — the choice persists across launches. Press **⌘⇧M** (configurable under **Advanced**) or reopen the app from Spotlight to bring it back.

## Uninstall

With Homebrew:

```bash
brew uninstall --cask perappmiddledrag
# Or also remove saved preferences:
brew uninstall --zap --cask perappmiddledrag
```

Or with the included script:

```bash
./uninstall.sh                 # Stop and remove /Applications/PerAppMiddleDrag.app
./uninstall.sh --remove-prefs  # Also remove saved preferences
```

Global macOS trackpad settings are never modified.

## License & Attribution

MIT License — see [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).

Original project: [NullPointerDepressiveDisorder/MiddleDrag](https://github.com/NullPointerDepressiveDisorder/MiddleDrag) (MIT).
