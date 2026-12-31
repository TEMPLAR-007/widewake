<p align="center">
  <img src="assets/AppIcon-1024.png" alt="WideAwake app icon" width="128">
</p>

# WideAwake

WideAwake is a menu-bar app for macOS that keeps your Mac awake while an external display is connected. It works on battery and AC power, and with the lid closed when Lid-Closed Mode is enabled.

## Requirements

- macOS 13 (Ventura) or later
- Apple Silicon or Intel Mac

## Install

### From a release

1. Download `WideAwake.dmg` from [Releases](https://github.com/TEMPLAR-007/widewake/releases).
2. Open the DMG and drag `WideAwake.app` to Applications.
3. Launch WideAwake.
4. Click the menu-bar icon and choose **Enable Lid-Closed Mode...**, then enter your Mac password.

WideAwake enables **Start at Login** automatically on first launch.

Release builds are ad-hoc signed, not notarized by Apple. The first time the app launches on another Mac, macOS shows "Apple could not verify 'WideAwake' is free of malware that may harm your Mac or compromise your privacy." This is Gatekeeper's standard message for apps without a Developer ID. To allow it:

1. Dismiss the dialog.
2. Open System Settings > Privacy & Security and scroll to Security.
3. Click **Open Anyway** next to WideAwake and confirm. Later launches open normally.

Alternatively, remove the quarantine flag from the installed app:

```bash
xattr -dr com.apple.quarantine /Applications/WideAwake.app
```

For a full install from Terminal that skips the dialog:

```bash
curl -fsSL -o /tmp/WideAwake.dmg https://github.com/TEMPLAR-007/widewake/releases/latest/download/WideAwake.dmg
mkdir -p /tmp/wideawake-dmg
hdiutil attach /tmp/WideAwake.dmg -nobrowse -quiet -mountpoint /tmp/wideawake-dmg
rm -rf /Applications/WideAwake.app
cp -R /tmp/wideawake-dmg/WideAwake.app /Applications/
hdiutil detach /tmp/wideawake-dmg -quiet
xattr -dr com.apple.quarantine /Applications/WideAwake.app
rm -f /tmp/WideAwake.dmg
open -a WideAwake
```

macOS also labels the background item "Unidentified Developer" for the same reason. Signing with an Apple Developer ID removes both warnings. See [Signing and notarization](#signing-and-notarization).

### From source

```bash
git clone https://github.com/TEMPLAR-007/widewake.git
cd widewake
./scripts/build-dmg.sh
open dist/WideAwake.dmg
```

The build needs Swift 5.9 or later (Xcode Command Line Tools).

## Usage

The menu-bar icon shows the current state:

| Icon | State |
|------|-------|
| Sun | Keeping the Mac awake |
| Moon | Normal sleep allowed |

The menu contains:

- **Status**: "Keeping Mac Awake" or "Allowing Sleep", with the connected external display name.
- **Enable Lid-Closed Mode...**: installs the privileged helper. Requires an administrator password once.
- **Update Lid-Closed Mode Helper...**: appears only when the installed helper is older than the copy bundled with the app. Replaces it in place and requires an administrator password.
- **Lid-Closed Mode**: appears after the helper is installed. Checked keeps the Mac awake with the lid closed, even on battery: the app holds sleep-prevention assertions and the helper disables lid-closed sleep. Unchecked releases the assertions and restores normal sleep. Closing the lid then puts the Mac to sleep within about 2 seconds, even if other apps hold sleep assertions. Toggling does not require a password.
- **Remove Lid-Closed Mode Helper...**: removes the helper and restores normal lid-closed sleep. Requires an administrator password.
- **About WideAwake**, **Quit WideAwake**.

WideAwake works automatically while Lid-Closed Mode is checked:

- External display connected: the app holds sleep-prevention assertions and the helper disables lid-closed sleep.
- External display disconnected: the app releases the assertions and the helper restores normal sleep.
- Unchecking Lid-Closed Mode releases everything at once. There is no need to quit the app.
- Quitting WideAwake releases the assertions and restores normal sleep.
- Start at Login is always enabled; there is no menu toggle.

With Lid-Closed Mode unchecked, WideAwake holds no sleep assertions and the helper runs `pmset -a disablesleep 0`. When the lid closes while the app is running, the helper forces sleep once with `pmset sleepnow`, so the lid behaves normally even if other apps hold sleep assertions. Waking with the lid still closed does not sleep again until the lid opens and closes, or Lid-Closed Mode is switched back on. Idle sleep with the lid open is left to macOS. On battery with the lid closed, wake from an external keyboard or mouse is not reliable; open the lid or press the power button.

## How it works

| Part | Mechanism |
|------|-----------|
| External display detection | `CGGetActiveDisplayList` and `CGDisplayIsBuiltin`, checked every 5 seconds |
| Idle sleep prevention | `IOPMAssertionCreateWithName` with `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep` |
| Lid-closed behavior | Root LaunchDaemon runs `pmset -a disablesleep 1` when Lid-Closed Mode is on, `0` when off, and forces sleep once on lid close when off |
| Start at Login | `SMAppService.mainApp` |
| Helper icon and name | Helper is installed as `/Library/Application Support/WideAwake/WideAwake` with the app icon attached; the LaunchDaemon declares `AssociatedBundleIdentifiers` |

Runtime files:

- `/tmp/wideawake.pid`: PID of the running app.
- `/tmp/wideawake.state`: `1` when the helper should disable lid-closed sleep (Lid-Closed Mode on), `0` otherwise.
- `/var/log/wideawake-helper.log`: helper log (root only).

### Lid-Closed Mode

macOS sleeps a Mac on battery when the lid closes. Idle-sleep assertions do not prevent that sleep. WideAwake installs a small root LaunchDaemon that runs the helper script and applies `pmset -a disablesleep 1` while an external display is connected and Lid-Closed Mode is on.

The helper applies these safeguards:

- Battery at or below 15% on battery power with the lid closed: restores `disablesleep 0` and puts the Mac to sleep. The floor clears when the Mac is plugged in or the lid opens.
- Lid closes while Lid-Closed Mode is off and the app is running: runs `pmset sleepnow` once per lid close, so other apps holding sleep assertions cannot keep the Mac awake with the lid shut.
- The state file says `0`: restores `disablesleep 0`.
- The app PID is missing, dead, or invalid: restores `disablesleep 0` and does not force sleep.
- The helper exits: restores `disablesleep 0`.

The app shows an explanation before the macOS password prompt. The prompt comes from WideAwake itself, not `osascript`. The password is needed only to install or remove the helper; toggling Lid-Closed Mode does not require it.

## Security

- The install and remove commands run directly through the authorization prompt. No temporary root scripts are written to `/tmp`.
- The helper reads `/tmp/wideawake.state` and `/tmp/wideawake.pid` only if they are regular files (symlinks are rejected). It caps reads at 16 bytes, requires a numeric PID greater than 1, and never writes to the state file.
- Installed files are owned by `root:wheel`: the helper script is mode 0755 and the LaunchDaemon plist is mode 0644.
- The helper's icon is applied to a staging copy outside the app bundle, so the signed bundle contains no extended attributes that would invalidate its signature.

## Background items and signing

In System Settings > General > Login Items & Extensions, WideAwake appears in two places:

- **Open at Login**: WideAwake, registered through `SMAppService.mainApp`.
- **Allow in the Background**: WideAwake with the app icon, the Lid-Closed Mode helper LaunchDaemon.

macOS shows "Unidentified Developer" for the background item because the app is ad-hoc signed and has no Apple-issued Developer ID. Signing and notarizing with an Apple Developer Program account removes that label and the Gatekeeper warning on other Macs.

### Signing and notarization

Store notarization credentials once:

```bash
xcrun notarytool store-credentials wideawake \
  --apple-id "you@example.com" \
  --team-id "TEAMID1234" \
  --password "app-specific-password"
```

Then build, sign, notarize, and staple:

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID1234)" \
NOTARY_PROFILE=wideawake \
./scripts/build-dmg.sh
```

When `SIGN_IDENTITY` is set, `build-dmg.sh` signs with the hardened runtime and a secure timestamp. When `NOTARY_PROFILE` is set, it submits the app and the DMG to `notarytool` and staples the tickets. Without either variable, it produces an ad-hoc signed build.

## Development

```bash
swift build -c release                 # release binary in .build/release/WideAwake
./scripts/test-helper.sh               # helper tests in a sandbox; stubs pmset and ioreg, needs no root
./scripts/build-dmg.sh                 # app bundle in .build/WideAwake-appbundle and dist/WideAwake.dmg
swift scripts/make-icon.swift assets   # regenerate assets/AppIcon.icns and AppIcon-1024.png
```

Project layout:

- `Sources/WideAwake/main.swift`: menu-bar app, helper installation, state handling.
- `helper/helper.sh`: privileged helper script.
- `helper/com.user.wideawake.helper.plist`: LaunchDaemon definition.
- `scripts/build-dmg.sh`: builds the app bundle, signs and optionally notarizes it, and creates the DMG.
- `scripts/test-helper.sh`: sandboxed regression tests for the helper.
- `scripts/make-icon.swift`: generates the app icon from the Lucide SVGs in `assets/`.
- `assets/`: icon sources and generated icon files.
- `.github/workflows/release.yml`: runs the helper tests, builds the DMG, and attaches it to tagged releases.

## License

MIT. See [LICENSE](LICENSE).

The app icon uses [Lucide](https://lucide.dev) glyphs under the ISC License. See [assets/LICENSE-lucide.txt](assets/LICENSE-lucide.txt). The menu-bar icons use Apple SF Symbols.
