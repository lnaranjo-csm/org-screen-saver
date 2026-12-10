# Org Screen Saver

A macOS menu bar app that covers your screen while you step away, **without locking your Mac**. Your apps, calls, downloads and Omni-Channel status keep running. Only the screen and the keyboard are taken over. The app never changes any status (Slack, Omni-Channel or otherwise).

> **Status: v1.6.0.** It compiles, the core logic has unit tests, and the app launches. The lock behavior itself (key blocking, force-quit blocking, Touch ID on the cover) is still being verified on real sessions. Work through [docs/TEST-CHECKLIST.md](docs/TEST-CHECKLIST.md) before relying on it, and keep test mode on while you do (see below). See [What's new](#whats-new) for recent changes.

## What it does

- Lives in the menu bar (no Dock icon).
- Starts on demand, after a countdown, on a schedule, with an optional keyboard shortcut, or (experimental) when your Bluetooth devices leave range.
- Opens a full-screen cover on every display showing your current wallpaper as a still image (or a custom image or looping video you choose), and nothing else. An optional message and a clock are shown on top.
- Hides and freezes the mouse pointer and ignores the mouse and keyboard, except:
  - **Touch ID** (default) and/or your **4-digit PIN** to unlock.
  - **F1 / F2** so you can still change brightness.
- Cannot be minimized, hidden, switched away from, quit or force-quit with the normal shortcuts (Cmd+Tab, Cmd+Q, Cmd+Opt+Esc and so on).
- Keeps the Mac awake while active so background work and presence continue.
- Takes a webcam photo when any key other than F1, F2 or a number is pressed.
- Logs everything it does (locks, unlocks, settings changes, permission problems) to a file.

## What's new

**1.6.0**
- **Esc brings the cover back.** If the cover ever loses focus while locked (for example after Alt+Tab, or when the Touch ID dialog closes and macOS hands focus to the app you were using), pressing **Esc** now takes focus back and restarts the Touch ID prompt, so the Mac can no longer end up stuck behind a cover that ignores you. Esc with a modifier (such as Cmd+Opt+Esc) is still ignored, and in test mode Esc still unlocks. macOS 14 and later often ignores a background app's request to activate itself, so if that happens the app asks Launch Services to activate it instead.
- **Automatic focus recovery.** The cover now retakes focus on its own: after a display change, screen wake or system wake (closing and opening the lid), and through a watchdog that refocuses the cover if it has not been the key window for 2 seconds. The watchdog leaves the system Touch ID dialog alone, since that dialog legitimately holds focus while it is showing. Esc stays available as a manual fallback.
- **Touch ID retries.** After Touch ID fails (for example "Biometric accessory is disconnected" while the lid is closed), the app now starts a new prompt every few seconds, so your finger works as soon as the sensor is back instead of needing a key press first. It also retries 2, 5 and 10 seconds after a display change or wake. The repeated error is written to the log once, then at most every 30 seconds.
- **Auto-unlock timeout for testing.** New setting in Settings > General: *Unlock automatically after a timeout (for testing)*, with a 1 to 240 minute stepper (default 5 minutes, off by default). It starts when the cover appears and unlocks with the log reason `auto-unlock timeout`. If test mode is also on, the shorter of the two timeouts applies.

**1.5.0**
- **Fixed Touch ID stopping after a display is connected or disconnected while locked.** macOS could silently drop the pending Touch ID request when the display setup changed, and the app then never asked again, so the cover could only be left by killing the app. The prompt is now restarted after every display change, and a prompt that gives no result for 15 seconds is restarted automatically.
- **Frozen cover recovery.** The watchdog (guard process) now also detects an app that is running but frozen. If the app stops responding for 15 seconds while locked, the guard force-quits it and relaunches it into the locked state, and the log records `app unresponsive`. Previously it only reacted to the app exiting.
- **Smoother display changes.** Display changes are coalesced (macOS often sends several notifications for one change), and covers for displays that did not change are kept instead of rebuilt, so a custom background video is no longer restarted on every display event. Video players are also released more cleanly.

**1.4.1**
- **Fixed "Install folder is not writable" when updating.** If you ran the app straight from Downloads (or from a mounted disk image), macOS runs it from a temporary read-only copy, so the in-app updater could not replace it. The updater now detects this, and also detects a folder it cannot write to such as `/Applications` without admin rights, and installs the new version into `~/Applications/Org Screen Saver.app` instead, then relaunches from there. The old copy in Downloads is left in place and can be deleted.
- **If you are on 1.4.0 or earlier and see that error**, move the app to `~/Applications` once and remove the quarantine flag (see [Install](#install)); updates work from there, and from 1.4.1 on the updater handles it for you.

**1.4.0**
- **New app icon.** Org Screen Saver now has its own icon instead of the generic macOS one. It shows in Finder, in System Settings > Privacy & Security next to the permissions the app asks for, and in the macOS permission prompts. The app still lives only in the menu bar, so there is still no Dock icon, and the menu bar lock icon is unchanged. If Finder keeps showing the old icon after an update, run `killall Finder Dock` in Terminal.

**1.3.0**
- **Live wallpaper removed.** The cover now shows your desktop wallpaper as a still image. Wallpaper apps such as Backdrop and the system aerial wallpapers pause playback when the desktop is covered, so the live capture froze after a few frames and could not be made to work. The Screen Recording permission, its Settings rows, the "live wallpaper" setting and the launch warm-up (the 1.2.2 prompt workaround) are gone, so macOS no longer asks for screen capture approval. You can remove the app's old Screen Recording entry in System Settings > Privacy & Security.
- **Custom cover background.** Settings > General > Cover background lets you choose your own image or video instead of the desktop wallpaper (**Choose File…**, **Change…**, **Remove**). Images are shown scaled to fill the screen. Videos (mp4, mov, m4v and other formats macOS can play) play muted and loop seamlessly on every display and stop on unlock. The file is copied into `~/Library/Application Support/OrgScreenSaver`, so moving or deleting the original does not break it; choosing a new file or Remove deletes the old copy. Files macOS cannot read or play are rejected with an alert. See [Cover background](#cover-background).
- **Fixed black camera snapshots.** The first frame after starting the camera was grabbed after 0.8 s, before auto-exposure had adjusted, giving an almost black photo. The first frame is now taken after 1.5 s, and near-black frames (average brightness under about 6%) are skipped for up to 4 s before whatever is available is saved, so a truly dark room still produces a photo. The camera stays on up to 6 s per capture.

**1.2.2**
- **Fixed the macOS "bypass the system window picker" prompt appearing under the cover**, which left the screen and Touch ID unusable. The launch warm-up only listed windows, which does not trigger that approval; only a real capture does. The warm-up now runs a tiny real capture while unlocked and repeats every 20 minutes (never while locked), and it is skipped when the guard relaunches into an existing lock. If the approval still expires mid-lock, the cover is unaffected only when live wallpaper is off, so turn it off if you want zero risk.

**1.2.1**
- **Fixed update checks failing with HTTP 403.** The updater now reads the public latest-release page instead of the GitHub REST API, whose 60-requests-per-hour per-IP limit is easily exhausted on shared office or VPN networks.

**1.2.0**
- **Settings reorganized.** Shortcut, Updates and Logs moved into the General tab as sections, and a new Permissions section shows live permission status with Grant buttons. The "Setup & Permissions..." menu item is removed; a failed lock now opens Settings at the right place instead.

**1.1.0**
- **Open Snapshots Folder** menu item, next to Open Log Folder (the same button also exists in Settings > Security).
- **Fixed a crash** when the cover appeared (Start Now, Lock In and schedules all hit it). The cover window now uses the plain `NSWindow` initializer.
- **Stable code signing.** `build-app-bundle.sh` now signs with your `CODESIGN_IDENTITY`, else the first "Apple Development" certificate in your keychain, else ad-hoc (with a warning). A stable signature keeps Accessibility and Camera grants across rebuilds. See [Signing and permissions](#signing-and-permissions).

## What it is not

A **privacy cover for the office**, not a replacement for the macOS lock screen. Someone with physical access can still hold the power button or kill the app remotely over SSH. A 4-digit PIN is fine for this use but is weak against a determined attacker.

## Requirements

- macOS 13 (Ventura) or later
- Xcode Command Line Tools (the installer offers to install them)

## Install

```bash
git clone <repo-url> org-screen-saver
cd org-screen-saver
./install.sh
```

This builds the app locally, installs it to `~/Applications/Org Screen Saver.app` and opens it. Building locally means macOS does not block it as "from an unidentified developer".

**From a GitHub release instead:** download `OrgScreenSaver-<version>.zip`, unzip, move the app to `~/Applications`, and run:

```bash
xattr -dr com.apple.quarantine "$HOME/Applications/Org Screen Saver.app"
```

### First-run setup

A setup window checks and requests each permission:

| Permission | Required | Used for |
|---|---|---|
| Accessibility | Yes | Blocking keys and shortcuts while active |
| Camera | No (on by default) | Photo on foreign key presses |
| Touch ID | Auto-detected | Unlocking. If the Mac has no Touch ID, a PIN is required |
| Bluetooth | Only if you use proximity | Auto-lock when devices leave range |

Then optionally set a **PIN** and a **recovery code** (8 digits, typed on the cover if you forget the PIN and Touch ID fails). After granting Accessibility you may need to reopen the app once.

## Use it

Click the lock icon in the menu bar:

| Item | What it does |
|---|---|
| Start Screen Saver Now | Covers the screen immediately |
| Lock In... | Starts after 5, 15, 30 or 60 minutes |
| Schedule... | One-time or repeating (weekday) schedules |
| Next / Cancel next schedule | Shows and cancels the next scheduled run |
| Settings... | All options (below) |
| Open Snapshots Folder | Opens the folder with the webcam photos |
| Open Log Folder | Opens the log directory |
| Check for Updates... | Looks for a new GitHub release |
| Quit | Disabled while the cover is active |

Lock In... adds a one-time schedule for 5, 15, 30 or 60 minutes from now. It appears under Schedule and "Next:" like any other schedule, and can be cancelled the same way.

### Settings

Settings has four tabs: General, Security, Schedule and Proximity.

- **General:** one scrolling page with these sections:
  - *General:* launch at login, keep display awake, optional auto-unlock timeout for testing, cover background (desktop wallpaper, or a custom image or video), optional **message** on the cover (empty by default).
  - *Permissions:* live status (checked every second) and a Grant button for Accessibility and Camera, plus Touch ID availability. Grant permissions here before locking: a macOS prompt that appears under the cover cannot be answered.
  - *Shortcut:* an optional global shortcut to start the screen saver. **Off by default.** It must include Control, Option or Command.
  - *Updates:* current version, automatic check on/off, check now, install updates from GitHub releases. "Check for Updates..." in the menu jumps straight to this section.
  - *Logs:* view the recent log, refresh it, and open the folder.
- **Security:** Touch ID on/off, PIN set/change/remove, recovery code, camera snapshot options (on/off, retention days, open folder). At least one of Touch ID or PIN must stay enabled.
- **Schedule:** add and delete one-time and repeating schedules. The app must be running (enable Launch at login). If the Mac is asleep at the scheduled time, it still starts on wake if less than 10 minutes late; otherwise that run is skipped.
- **Proximity (experimental):** choose which paired Bluetooth devices to watch. When all of them disconnect for N seconds the screen saver starts. It only arms after a device has been seen connected, and needs the device to reconnect before it can trigger again. Works best with devices macOS reports as connected, like headphones. Phones and watches often do not show as connected, so results vary.

### Unlocking

Touch ID is offered automatically when the cover appears, again after any key press, again after a display is connected or disconnected or the Mac wakes, and every few seconds if the previous attempt failed.

**If the cover loses focus, press Esc.** It brings the cover back to the front and restarts the Touch ID prompt. The app also does this automatically after display changes and wake, and a watchdog refocuses the cover after 2 seconds without focus. If you use a PIN, just type it (there is no text box; dots fill as you type).

- Wrong PIN: the dots shake and clear. After 3 wrong tries there is a 30-second wait, from the 6th a 5-minute wait.
- With a recovery code enabled, a wrong 4-digit entry stays pending until 8 digits are typed or 4 seconds pass.
- F1 / F2 adjust brightness at any time.

### Cover background

By default the cover shows your current desktop picture as a still image (black if it cannot be read). In **Settings > General > Cover background** you can instead pick a custom image or video:

- **Images:** anything macOS can open (png, jpg, heic and so on), scaled to fill each display.
- **Videos:** mp4, mov, m4v and other playable formats. Muted, looped, scaled to fill. Large files take disk space and playback uses some battery while covered.
- The chosen file is copied to `~/Library/Application Support/OrgScreenSaver/`; **Remove** deletes the copy and returns to the desktop wallpaper.
- Live wallpapers from other apps (Backdrop and similar) cannot be shown, because they pause while the screen is covered. Export a clip of one and use it as a custom video.

### Camera snapshots

Every key other than F1, F2 or a digit takes a photo, limited to one every 5 seconds and 100 per lock session. Photos are saved to `~/Library/Application Support/OrgScreenSaver/Snapshots/` (owner-only permissions) and deleted automatically after the retention period (30 days by default). The camera light turns on briefly each time. A video call using the camera can prevent a photo; this is logged.

## Signing and permissions

macOS ties Accessibility and Camera approvals to the app's code signature. With the default ad-hoc signature every rebuild is a "new app" and the approvals stop working. To keep them across rebuilds, sign every build with the same certificate:

1. In Xcode: Settings > Accounts > add your Apple ID > Manage Certificates > **+** > **Apple Development**. (A self-signed code-signing certificate from Keychain Access also works: pass its name with `CODESIGN_IDENTITY`.)
2. Check it: `security find-identity -v -p codesigning` should list it.
3. Build as usual (`./install.sh`). The output shows `Signing (identity: Apple Development: ...)`. Override with `CODESIGN_IDENTITY="Name" ./install.sh`.
4. Grant the permissions once after the first signed build (remove stale entries in System Settings first).

Keep the certificate and its private key in your login keychain. Development certificates expire after a year, and a new certificate means granting permissions again.

**If the identity is listed as invalid** (`0 valid identities found`, or `codesign` fails with `errSecInternalComponent`): macOS is missing Apple's intermediate certificate. Download *Worldwide Developer Relations - G3* from <https://www.apple.com/certificateauthority/> and import it into the login keychain (`security import AppleWWDRCAG3.cer -k ~/Library/Keychains/login.keychain-db`).

Downloaded release builds are signed by the maintainer, not by you, and may need `xattr -dr com.apple.quarantine` (see Install). Local builds are never quarantined.

### Permission prompts and the cover

The cover sits above everything and blocks the mouse and keyboard, so a macOS permission prompt that appears while it is up cannot be seen or answered. Grant permissions in the setup window before locking. If you ever get stuck behind one, unlock with your PIN or Touch ID; the prompt is waiting once the cover is gone.

## Test mode (for development)

Test mode is **off by default** and is **not available in the app's menus or settings**. To enable it, edit:

```
~/Library/Application Support/OrgScreenSaver/config.json
```

```json
{
  "testMode": true,
  "testAutoUnlockMinutes": 5
}
```

The file is created automatically on first launch. It is read every time the cover starts, so no restart is needed. While test mode is on, **ESC unlocks immediately**, the cover auto-unlocks after `testAutoUnlockMinutes`, and a yellow "TEST MODE" label is shown. Set it back to `false` for normal use. Whether test mode was on is written to the log each time.

## Logs

`~/Library/Logs/OrgScreenSaver/orgscreensaver.log`, rotated at 5 MB (5 files kept). Records app start and quit, lock and unlock (with reason and duration), foreign key presses (key code only), wrong PIN attempts, settings changes, schedule events, proximity events, snapshots, permission problems and update checks. **PIN digits, recovery codes and typed characters are never logged.**

## Updates

Releases are published on GitHub. The app checks `https://github.com/<owner>/<repo>/releases/latest` (on start and daily, if enabled; it follows the redirect to the newest tag, so it is not subject to the GitHub API's per-IP rate limit), and **Settings > Updates > Install** downloads the zip, verifies its SHA-256 against the release's `.sha256` file, verifies the code signature, replaces the app and relaunches. Installing is refused while locked and if the checksum asset is missing. This is the only network access the app makes. Release notes are not shown in the app; they are on the release page.

Maintainers: see [docs/RELEASING.md](docs/RELEASING.md).

## Troubleshooting

| Problem | Fix |
|---|---|
| "Accessibility permission needed" | Grant it in System Settings > Privacy & Security > Accessibility, then reopen the app |
| Shortcuts or permissions stop working after a rebuild | The build was signed ad-hoc or with a different certificate. Sign with a stable certificate (see [Signing and permissions](#signing-and-permissions)), then remove and re-add the app in Accessibility |
| Wallpaper is black | The desktop picture could not be read. Choose a custom image in Settings > General > Cover background |
| A permission prompt appeared under the cover | Unlock with PIN / Touch ID, answer the prompt, and grant permissions in Settings > General > Permissions before locking |
| App crashes when the cover starts | Update to 1.1.0 or later (fixes a `CoverWindow` initializer crash). Crash reports are in `~/Library/Logs/DiagnosticReports` |
| `0 valid identities` when signing | Install Apple's WWDR G3 intermediate certificate (see [Signing and permissions](#signing-and-permissions)) |
| No snapshots | Grant Camera permission; check the log for "snapshot" lines |
| Touch ID does nothing on the cover | Check the log for "Touch ID not accepted" or "Touch ID prompt had no result; restarting it"; press any key to ask again, and set a PIN as a fallback. Press Esc to refocus the cover and restart the prompt. Update to 1.6.0 or later: it retries automatically after a failure, and 1.5.0 fixed it stopping after plugging in a display. With the lid closed and no external Touch ID keyboard, the sensor is unavailable |
| Cover loses focus (for example after Alt+Tab or closing the lid) | Press Esc. Update to 1.6.0 or later to recover automatically. The log shows `cover not focused` and `refocused the cover` lines |
| Cover froze while locked | Update to 1.5.0 or later: the guard force-quits a frozen app after 15 s and relaunches it locked (look for `app unresponsive` in the log) |
| Stuck and cannot unlock | From another Mac via SSH: `pkill -f OrgScreenSaver`. Last resort: hold the power button |

## Uninstall

```bash
./uninstall.sh
```

Removes the app, settings, snapshots, logs and Keychain entries.

## Privacy

Everything stays on your Mac. The PIN and recovery code are stored only as salted PBKDF2 hashes in your Keychain. The only network request is the optional GitHub update check.

## License

Copyright (C) 2026 Luis Naranjo. Org Screen Saver is free software, licensed under the [GNU General Public License v3.0](LICENSE) (GPL-3.0-or-later). You can use, modify and redistribute it under those terms; derivative works you distribute must also be released under the GPL with source available. There is no warranty.

## For developers

```bash
swift test          # unit tests for the core logic
make app            # builds dist/Org Screen Saver.app (honors CODESIGN_IDENTITY, UPDATE_REPO)
make release        # builds dist/OrgScreenSaver-<version>.zip and .sha256
```

The app icon lives in `assets/` (`AppIcon.png` is the 1024px master, `AppIcon.icns` is what the build copies into the bundle). To change it, replace `AppIcon.png` and regenerate the `.icns` with `iconutil`; see [docs/RELEASING.md](docs/RELEASING.md#app-icon).

See [docs/PLAN.md](docs/PLAN.md) for architecture and diagrams.
