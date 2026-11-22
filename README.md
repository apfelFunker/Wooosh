# Wooosh

Wooosh is a background macOS app that clears selected system caches through a safety gate.

## Overview

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/wooosh-mark-dark.png">
  <img alt="Wooosh" src="./docs/assets/wooosh-mark.png" width="72">
</picture>

![One sweep by Wooosh: 34.01 GB freed across 1347 items in 1.8 seconds, free space from 176.52 GB to 210.53 GB](./docs/assets/sweep.png)

The cleanup engine targets configured system-service caches and regenerable development files. It checks candidate paths, age and open file handles before deleting them.

## Requirements

- macOS 14 or newer, as specified in `Wooosh/project.yml`.
- Full Disk Access for protected cache locations.
- Xcode, XcodeGen and Developer ID signing to use the release build script.

## Installation

1. Download the current `Wooosh-x.y.z.zip` from [Releases](../../releases)
2. Unpack it and **drag Wooosh.app into your Applications folder**
3. Open it and follow the permission setup window.

On its first start, Wooosh registers itself as a login item. Removing the app also removes its login-item registration.

The release script supports Developer ID signing and notarization. Check the build result when distributing a locally built package.

### Full Disk Access

The app checks whether protected cache locations can be read. If access is blocked, it shows the setup window and sends a notification.

1. Open System Settings > Privacy & Security > Full Disk Access.
2. Add Wooosh from Applications and enable it.
3. Reopen Wooosh if macOS quits it while changing the permission.

A stable code signature helps retain permissions between updates.

### Build from source

Run from the repository root:

```bash
brew install xcodegen
export DEVELOPMENT_TEAM=XXXXXXXXXX
cd Wooosh
./build-release.sh
```

Supply your own Apple Developer team ID. The Xcode project is generated from `project.yml` and is not checked in.

The release script archives the app, exports it with Developer ID signing and hardened runtime, creates ZIP and DMG packages, and attempts notarization using a local keychain profile.

### Credentials for notarising

Once per machine:

```bash
xcrun notarytool store-credentials "wooosh-notary" \
    --apple-id "<Apple-ID>" --team-id $DEVELOPMENT_TEAM
```

That asks for an app-specific password (appleid.apple.com → Sign-In and Security
→ App-Specific Passwords) and keeps it in the keychain. Without the profile the
script still builds a signed app, but skips notarising and says so plainly.

The script archives with automatic signing and applies Developer ID signing during export. It can create a signed package without notarization when the keychain profile is missing; check its final status before distributing the result.

## Usage

Wooosh runs in the background after setup. Use its setup window to resolve permissions or request temporary-file cleanup.

### Cleanup targets

The engine targets system-service caches and regenerable development files:

| Target | Minimum age | Scope |
| --- | --- | --- |
| `cloudkit.bird` | 2 hours | iCloud Drive transfer staging |
| `pasteboard.handoff` | 1 hour | Universal Clipboard archives |
| `xcode.devicesupport` | 60 days | Device support files |
| `simulators.unavailable` | Not applicable | Simulators whose runtime is unavailable |
| `iconservices` | 7 days | System icon cache; disabled by default because it requires root |

The **Clear Temporary Files** button requests cleanup of `$TMPDIR`. It leaves open and recently modified files alone and does not run on a timer.

### Safety checks

The safety gate rejects candidates when it cannot complete a check. It verifies allowed roots, protected paths, resolved symlinks, volume boundaries, minimum age and open file handles. Cleanup removes eligible children of target containers rather than the containers themselves. If the open-file snapshot fails, the sweep is cancelled.

Application caches, cloud documents, keychains, Downloads and other protected or observed paths are outside the cleanup target list. See `TargetCatalogue.observed` for the measured paths that are never swept.

### Scheduling

By default, the app schedules a sweep every 15 minutes and shortly after launch. CloudKit file events start a 90-second collection window before another sweep. Age and open-file checks still apply when a sweep runs.

### Configuration

Optional. `~/Library/Application Support/Wooosh/config.json`

```json
{
  "enabled": true,
  "dryRun": false,
  "sweepIntervalMinutes": 15,
  "watchDebounceSeconds": 90,
  "maxSweepSeconds": 600,
  "verboseLogging": false,
  "targets": { "cloudkit.bird": { "minimumAgeHours": 6 } }
}
```

Log: `~/Library/Logs/Wooosh/wooosh.log`

## Documentation

- [Cleanup targets](Wooosh/Sources/Engine/Targets.swift)
- [Safety gate](Wooosh/Sources/Engine/SafetyGate.swift)
- [Build script](Wooosh/build-release.sh)

## Contributing

Keep cleanup targets narrowly scoped and preserve the fail-closed safety checks. Include verification steps for changes to paths, grace periods or open-file handling.

## License

MIT. See [LICENSE](LICENSE).
