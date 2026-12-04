import Foundation

/// Keeps macOS from reopening every app, and every window of it, after a
/// restart.
///
/// Restart and shut down ask "Reopen windows when logging back in", and the box
/// remembers its last state. loginwindow keeps that state per machine in
/// `~/Library/Preferences/ByHost/com.apple.loginwindow.<UUID>.plist`:
///
///  * `TALLogoutSavesState` — whether the box starts ticked, and so whether
///    logout writes down the running apps at all;
///  * `LoginwindowLaunchesRelaunchApps` — whether login acts on that list.
///
/// Both go to `false`. Wooosh writes them on start, on every interval and on
/// wake, because ticking the box once in the dialog writes `true` back — a
/// single write would hold only until the next restart.
///
/// Nothing is removed and nothing is locked. Turning the switch off deletes the
/// two keys again, which is exactly the state a Mac ships in.
enum FreshStart {

    private static let domain = "com.apple.loginwindow" as CFString
    private static let savesStateKey = "TALLogoutSavesState" as CFString
    private static let relaunchKey = "LoginwindowLaunchesRelaunchApps" as CFString

    private static let enabledKey = "wooosh.freshStart"

    /// On unless the user turned it off. A Mac that reopens a wall of apps at
    /// every start is the complaint this exists for, so the default is the fix.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue {
                enforce()
            } else {
                restoreSystemDefault()
            }
        }
    }

    /// Whether macOS would reopen apps after the next restart, as loginwindow
    /// reads it right now. An absent key means "yes" — that is the default.
    static var macOSReopensApps: Bool {
        (readBool(savesStateKey) ?? true) && (readBool(relaunchKey) ?? true)
    }

    /// Writes the two keys when the switch is on and they are not already set.
    /// Cheap enough to call on every tick: two reads, and writes only on drift.
    static func enforce() {
        guard isEnabled else { return }
        guard readBool(savesStateKey) != false || readBool(relaunchKey) != false else { return }

        write(savesStateKey, kCFBooleanFalse)
        write(relaunchKey, kCFBooleanFalse)
        if CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) {
            Log.shared.info("Fresh start: macOS will no longer reopen apps after a restart")
        } else {
            Log.shared.warn("Fresh start: the loginwindow preferences could not be written")
        }
    }

    /// Hands the decision back to macOS by removing both keys.
    static func restoreSystemDefault() {
        write(savesStateKey, nil)
        write(relaunchKey, nil)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        Log.shared.info("Fresh start off: macOS decides again whether apps reopen")
    }

    // MARK: - CFPreferences

    private static func readBool(_ key: CFString) -> Bool? {
        CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            as? Bool
    }

    private static func write(_ key: CFString, _ value: CFPropertyList?) {
        CFPreferencesSetValue(key, value, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
}
