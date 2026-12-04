<h1>
  <img alt="Wooosh logo" src="./docs/assets/Wooosh-icon.png" width="70" valign="middle">
  &nbsp;Wooosh
</h1>

Wooosh is a background macOS app that clears selected system caches through a safety gate.

The cleanup engine targets configured system-service caches and regenerable development files. It checks candidate paths, age and open file handles before deleting them.

Fresh start keeps macOS from reopening every app that was running at shutdown, hidden ones included, along with all of their windows.

<img src="./docs/assets/hero.jpg" width="830" alt="Wooosh on a MacBook in front of a red curtain: disk usage, the day-by-day chart of free space and the automatic cleanup targets">

## Get started

### Requirements

- macOS 14 or newer, as specified in `Wooosh/project.yml`.
- Full Disk Access for protected cache locations.
- Xcode, XcodeGen and Developer ID signing to use the release build script.

### Installation

1. Download the current `Wooosh-x.y.z.dmg` from [Releases](../../releases)
2. Open it and **drag Wooosh.app into your Applications folder**
3. Open it and follow the permission setup window.

On its first start, Wooosh registers itself as a login item. Removing the app also removes its login-item registration.

The release script supports Developer ID signing and notarization. Check the build result when distributing a locally built package.

#### Full Disk Access

The app checks whether protected cache locations can be read. If access is blocked, it shows the setup window and sends a notification.

1. Open System Settings > Privacy & Security > Full Disk Access.
2. Add Wooosh from Applications and enable it.
3. Reopen Wooosh if macOS quits it while changing the permission.

A stable code signature helps retain permissions between updates.

##### Build from source

Run from the repository root:

```bash
brew install xcodegen
export DEVELOPMENT_TEAM=XXXXXXXXXX
cd Wooosh
./build-release.sh
```

Supply your own Apple Developer team ID. The Xcode project is generated from `project.yml` and is not checked in.

The release script archives the app, exports it with Developer ID signing and hardened runtime, notarizes it and staples the ticket, then builds a DMG around it and notarizes and staples that too, using a local keychain profile. `NOTARY_PROFILE=none` skips notarization for a quick signed build to try out; the DMG stays unsigned when `codesign` cannot reach the Developer ID identity Xcode manages, and is notarized either way.

#### Credentials for notarising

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

Wooosh runs in the background after setup. Open the app again to show its window: it resolves permissions, requests temporary-file cleanup and has a switch for each core feature, automatic sweeps and fresh start.

The chart at the top shows free space day by day, with a green mark on the days Wooosh cleared something; pointing at a day gives its numbers. Its first days are rebuilt from the log.

### Cleanup targets

The engine targets system-service caches and regenerable development files:

| Target | Minimum age | Scope |
| --- | --- | --- |
| `cloudkit.bird` | 2 hours; 10 minutes when space runs low; at once for repeat copies | iCloud Drive transfer staging |
| `cloudkit.bird.clones` | 2 hours; 10 minutes when space runs low | Clones the transfer layer makes of staged files |
| `cloudkit.bird.partial` | 2 hours; 10 minutes when space runs low | Chunks of abandoned transfers |
| `pasteboard.handoff` | 1 hour | Universal Clipboard archives |
| `xcode.devicesupport` | 60 days | Device support files |
| `simulators.unavailable` | Not applicable | Simulators whose runtime is unavailable |
| `iconservices` | 7 days | System icon cache; disabled by default because it requires root |

Space runs low when less than a tenth of the disk, or under 20 GB, is free. A download that fails stages the whole item again on every attempt; when the same content is staged more than once, every copy but the newest goes in the next sweep.

Wooosh also reads `brctl status` after every sweep. When an iCloud Drive download of a gigabyte or more keeps failing, or is bigger than the space left, it sends a notification and shows the item in the window, with the processes that asked for it and a **Keep in iCloud Only** button. Listing the inside of a package that is not downloaded, such as a Final Cut Pro library, makes iCloud fetch all of it, so a stray `find` over iCloud Drive is enough to start one.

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

Fresh start is on by default. macOS keeps “Reopen windows when logging back in” per machine in `~/Library/Preferences/ByHost/com.apple.loginwindow.<UUID>.plist`. Wooosh sets `TALLogoutSavesState` and `LoginwindowLaunchesRelaunchApps` there to `false` at launch, every five minutes and on wake, because ticking the box in the restart dialog once writes `true` back. Nothing is locked or deleted; switching it off removes both keys, which is the state a Mac ships in. Apps added as login items still open.

## Next steps

- [Cleanup targets](Wooosh/Sources/Engine/Targets.swift)
- [Safety gate](Wooosh/Sources/Engine/SafetyGate.swift)
- [Fresh start](Wooosh/Sources/App/FreshStart.swift)
- [Build script](Wooosh/build-release.sh)

## Contributing

Keep cleanup targets narrowly scoped and preserve the fail-closed safety checks. Include verification steps for changes to paths, grace periods or open-file handling.

## License

MIT. See [LICENSE](LICENSE).
