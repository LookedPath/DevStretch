<img src="artwork/DevStretch.png" alt="DevStretch icon" width="104">

# DevStretch

A native macOS 14+ menu bar app for guided desk stretches. It runs without a Dock icon. The default routine has five exercises and two minutes of movement, plus two seconds to switch sides on each bilateral exercise.

## Getting started

1. [Install DevStretch](#updates-and-installation) and open it from Applications.
2. On your work network, choose **Use Current Network**. You can also try a stretch without enabling reminders.
3. Allow notifications for banners. If notifications are denied, **Due** still appears in the menu.
4. Open **Settings** with Command-comma while the menu is open.

## Settings

- **General** manages launch at login, the optional Control-Option-Command-S global shortcut, work networks, notification testing, exercise chimes, and local history. Test banners never start or snooze a session.
- **Schedule** controls working days, reminder and snooze intervals, idle detection and breaks. All weekdays are enabled by default, with a 60-minute interval and a 10-minute snooze. Enabled breaks apply every day, including overnight. Overlapping breaks run continuously. Equal start and end times disable a window.
- **Routine** lets you expand each exercise to change timing, repetitions, order or inclusion. Keep at least one exercise enabled. Edits take effect next session. Automatic timer start defaults to on. Automatic advancement defaults to off and can also complete the last step.
- **Appearance** controls the menu countdown, reduced motion and illustration style. The app also respects the system Reduce Motion setting.

### Matching work networks

The app compares the default router IP using SystemConfiguration and NWPathMonitor. General → Advanced lets you add multiple gateways manually, remove them, or restrict a gateway to the connected network interface. Two locations can share a router IP and interface, so a match cannot uniquely identify a location. The existing single-gateway setting migrates automatically.

When a VPN takes over the default route, DevStretch checks whether macOS still reports the previous Wi-Fi or Ethernet gateway on the same interface. If the route disappears or a tunnel takes over without a verified match, DevStretch holds the current schedule and session for up to 30 seconds. Reminders wait for confirmation. A different physical gateway, an unconfirmed connection at wake, or an expired grace period ends the work session. Connecting to a VPN from outside work does not by itself start a grace period.

### Reminder behavior

Only one reminder is active at a time. **Add 10 min** extends a countdown. **Snooze** replaces a due reminder or session with a new countdown. Pause for 30 minutes, an hour, until local midnight, or until resumed. Leaving work or entering a break clears the reminder. Returning starts a fresh interval unless a timed pause still applies.

DevStretch saves the next reminder time, snoozes, extensions, and pauses locally. If a stretch is due at 10:30 and you reboot at 10:15, it remains due at 10:30. When the app reopens, it waits for network detection. A missed reminder becomes due once. An already due reminder stays due without repeating its banner. Scheduled breaks and days off still reset the interval. Closing the app mid-exercise preserves the prior reminder schedule. The individual exercise timer starts over.

Enable **Launch DevStretch automatically at login** in General to resume after a reboot without opening the app manually. Reminders require the app to be running.

With idle detection enabled, the app checks elapsed time since the last input without collecting keystrokes. After five minutes of inactivity during a countdown, it defers reminders and restarts the interval on return. Optional history stores up to 1,000 completion timestamps in local preferences. Turning recording off keeps previous entries until you choose **Clear History**.

### Session controls

- **Space** starts or pauses the timer. **Command-R** resets it.
- **Return** advances or finishes. **Command-Left** goes back.
- Choosing a side starts that side from its beginning. Exercise timers and animations stay in sync.
- **Show Active Session** brings the existing window forward. Closing early restores the preceding countdown, pause, or due state. Completion starts a fresh interval at work and shows a brief summary.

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
