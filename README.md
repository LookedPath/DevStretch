<img src="artwork/DevStretch.png" alt="DevStretch icon" width="104">

# DevStretch

A native macOS 14+ menu bar app for guided desk stretches. It runs without a Dock icon. The default routine has five exercises and two minutes of movement, plus two seconds to switch sides on each bilateral exercise.

## Getting started

1. [Install DevStretch](#updates-and-installation) and open it from Applications.
2. On your work network, choose **Use Current Network**. You can also try a stretch without enabling reminders.
3. Allow notifications for banners. If notifications are denied, **Due** still appears in the menu.
4. Open **Settings** with Command-comma while the menu is open.

## Settings

- **General** manages launch at login, the customizable global shortcut (defaults to Control-Option-Command-S), work networks (with automatic router MAC pinning) or an optional **Remind on any network** mode, notification testing, exercise chimes, automation URL commands, and a link to History. Test banners never start or snooze a session.
- **Schedule** controls working days, optional working hours (including overnight shifts), reminder/snooze intervals, repeat reminders for unanswered banners, automatic holds during meetings/screen sharing/Focus modes, idle detection, and breaks. All weekdays are enabled by default, with a 60-minute interval and a 10-minute snooze. Enabled breaks apply every day, including overnight. Overlapping breaks run continuously. Equal start and end times disable a window.
- **Routine** lets you expand each exercise to change timing, repetitions, order or inclusion. Keep at least one exercise enabled. Edits take effect next session. Automatic timer start defaults to on. Automatic advancement defaults to off and can also complete the last step.
- **History** tracks completed and skipped sessions locally (up to 1,000 entries each), workday-aware current/best streaks, completion rate, and a 14-day chart. Turning recording off keeps previous entries until you choose **Clear History…**.
- **Appearance** controls the menu countdown, reduced motion and illustration style. The app also respects the system Reduce Motion setting.

### Matching work networks

The app compares the default router IP and (when available) its hardware (MAC) address from the kernel ARP/NDP neighbor table via `sysctl`—no Location Services or extra permissions are required. Choosing **Use Current Network** automatically pins the router MAC so a home router sharing a common IP like `192.168.1.1` will not match. General → Advanced lets you add multiple gateways manually, remove them, or toggle interface and router MAC restrictions per gateway. The existing single-gateway setting migrates automatically.

When a VPN takes over the default route, DevStretch checks whether macOS still reports the previous Wi-Fi or Ethernet gateway on the same interface. If the route disappears, a tunnel takes over, or a pinned router MAC is still resolving, DevStretch holds the current schedule for up to 30 seconds. Reminders wait for confirmation. A different physical gateway, mismatched MAC address, unconfirmed connection at wake, or an expired grace period ends the work schedule without closing an exercise that is already open. Connecting to a VPN from outside work does not by itself start a grace period.

### Reminder behavior

Only one reminder is active at a time. **Add 10 min** extends a countdown. **Snooze** replaces a due reminder or due session with a new countdown; **Skip** records a skip (when history is enabled) and starts a full fresh interval. Starting early shows **Not Now** so your existing countdown is preserved. Optionally repeat unanswered reminders every 1–60 minutes, or hold reminders automatically while a camera/microphone is active, your screen is shared/mirrored, or Focus/Do Not Disturb is enabled—held reminders appear silently in the menu bar and deliver once you are free. Pause for 30 minutes, an hour, until local midnight, or until resumed. Leaving work or entering a break clears any active reminder without closing a session in progress. Returning starts a fresh interval unless a timed or indefinite pause still applies.

DevStretch saves the next reminder time, snoozes, extensions, and pauses locally. If a stretch is due at 10:30 and you reboot at 10:15, it remains due at 10:30. When the app reopens, it waits for network detection. A missed reminder becomes due once. An already due reminder stays due without repeating its banner. Scheduled breaks, days off, and unattended gaps of 6 hours or more reset the interval. Closing the app mid-exercise preserves the prior reminder schedule. The individual exercise timer starts over.

Enable **Launch DevStretch automatically at login** in General to resume after a reboot without opening the app manually. Reminders require the app to be running.

With idle detection enabled, the app checks elapsed time since the last input without collecting keystrokes. After five minutes of inactivity during a countdown, it defers reminders and restarts the interval on return.

### Automation & Shortcuts

DevStretch supports Apple Shortcuts actions (**Start Stretch Session**, **Snooze Stretch Reminder**, **Skip Stretch Reminder**, **Pause Stretch Reminders**, **Resume Stretch Reminders**, **Get Stretch Status**), a **Focus Filter** (`System Settings → Focus`), and the `devstretch://` URL scheme:

- `devstretch://start` — open or bring forward a stretch session
- `devstretch://snooze` or `devstretch://snooze?minutes=15` — snooze a due/held reminder
- `devstretch://skip` — skip the current reminder and restart the interval
- `devstretch://extend` or `devstretch://extend?minutes=20` — extend the active countdown
- `devstretch://pause?minutes=30`, `devstretch://pause?until=tomorrow`, or `devstretch://pause` — pause reminders
- `devstretch://resume` or `devstretch://toggle-pause` — resume or toggle pause
- `devstretch://focus?hold=on` / `devstretch://focus?hold=off` — set automation Focus hold
- `devstretch://settings` — open Settings

### Session controls

- **Space** starts or pauses the timer. **Command-R** resets it.
- **Return** advances or finishes. **Command-Left** goes back.
- Choosing a side starts that side from its beginning. Exercise timers and animations stay in sync.
- **Show Active Session** brings the existing window forward. Closing early restores the preceding countdown, pause, or due state. Completion closes the window and starts a fresh interval at work.

## Updates and installation

Open the [latest GitHub release](https://github.com/LookedPath/DevStretch/releases/latest). Download the DMG, open it, drag **DevStretch** onto **Applications**, eject the disk image, then launch the app from Applications. For ZIP-only releases, extract the DevStretch ZIP and move the app to Applications manually.

The release runs on Intel and Apple Silicon Macs. It is ad-hoc signed and has no Apple notarization. If macOS blocks the first launch, verify the download and follow [Apple’s guidance for opening an app from an unidentified developer](https://support.apple.com/en-us/102445) only if you trust its source.

Release builds include [Sparkle 2](https://sparkle-project.org/). Choose **Check for Updates…** from the menu, or open **Settings → Updates** for daily or weekly checks, optional automatic installation, and release notes. Sparkle asks permission for automatic checks. It verifies signed update feeds and archives. Checking contacts GitHub Pages and downloads use GitHub Releases. During an exercise, manual checks are disabled and update relaunches are deferred until the session ends.

For maintainers, see [Publishing a release](RELEASING.md) for signing keys, GitHub Pages and CalVer tags.

## Build and run

Use the macOS Swift toolchain and a macOS 14 or newer SDK.

```sh
./scripts/build_app.sh
open build/DevStretch.app
```

The script creates a local ad-hoc signed bundle with Sparkle, the menu bar Info.plist and routine.json. Local builds omit the public update channel. Use the bundled app for notification and login-item testing. This local build is not notarized for distribution.

After building the app, run `./scripts/build_dmg.sh` to create and verify `build/DevStretch.dmg`. The script installs hash-pinned tools into a local Python virtual environment. To regenerate the multi-resolution app icon from `artwork/DevStretch.png`, run `./scripts/build_icon.sh` before building.

Alternatively, open DevStretch.xcodeproj in Xcode and run the DevStretch scheme. If Xcode reports incompatible first-launch components after an update, complete Xcode's first-launch setup.

## Tests

```sh
swift test
python3 -m unittest discover -s scripts
```

The suite uses isolated defaults, simulated network changes, and controlled clocks. Before distributing, also check real notification delivery and actions, login registration, shortcut conflicts, multiple displays, sleep/wake, and switching between physical networks.
