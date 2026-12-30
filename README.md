<p align="center"><img src="docs/icon.png" width="128" alt=""></p>
<h1 align="center">Awake Anyway</h1>
<p align="center">Close the lid. Your Mac stays awake anyway.</p>

Awake Anyway is a small macOS menu bar app with two switches:

- **Keep Screen On** stops the display from dimming and the Mac from dozing off. Close the lid and it sleeps as usual.
- **Stay Awake with Lid Closed** lets a build, a download or a coding agent finish while the MacBook is shut.

Each one can run until you turn it off or for a set time. Pick which times the menu offers under Settings > Choose Durations, or choose Other to set hours and minutes just for now. Lid mode can also run for as long as Claude Code or Codex is working.

<p align="center"><img src="docs/menu.png" width="296" alt="The Awake Anyway menu, with Keep Screen On ticked"></p>

| | In the menu bar |
| --- | --- |
| <img src="docs/empty.png" width="36" alt="Empty cup"> | Your Mac sleeps as usual |
| <img src="docs/full.png" width="36" alt="Steaming cup"> | The screen stays on |
| <img src="docs/lidded.png" width="36" alt="Cup with a lid"> | Awake, even with the lid closed |
| <img src="docs/paused.png" width="36" alt="Empty cup with a lid"> | Lid mode is paused, or waiting for your permission |

## What happens when you close the lid

A closed laptop that stays awake can cook in a bag, drain its battery, or sit there unlocked. In lid mode, Awake Anyway does the following:

- It locks the Mac and turns the backlight off as the lid closes. If someone unlocks the Mac remotely and leaves, it locks again after five minutes without input. You can turn locking off.
- On battery it pauses at 30% (or 50, 20 or 10). It resumes when you plug in, or once the battery is 10 points above that limit.
- If macOS reports serious heat for a full minute with the lid closed, it pauses until you open the lid.
- If the Mac loses its connection, the app briefly turns Wi-Fi off and back on so macOS can try to reconnect. It tries for up to five minutes.
- When it pauses or its time is up, it puts the Mac to sleep. macOS only sleeps at the moment a lid closes, so lifting the block on a Mac that is already shut would leave it running until the battery is empty.
- With an external display connected it neither locks nor sleeps, because then a closed lid means you are at a desk.
- After a restart lid mode starts off. If automatic start is enabled, agent activity can turn it on again.

The menu shows when and why lid mode last paused. **History** keeps the last 30 events across restarts.

## Install

Download Awake-Anyway.zip from the [latest release](https://github.com/tastanmert/awake-anyway/releases/latest), unzip it, move Awake Anyway to your Applications folder and open it.

The first time you use lid mode, macOS asks you to allow the app's helper in System Settings > General > Login Items & Extensions. Keep Screen On needs no permission.

You need macOS 14 or later, on Apple Silicon or Intel. So far it has only been tried on Apple Silicon with macOS 27. The app is in English and Turkish and follows your system language.

To uninstall, quit Awake Anyway and move it to the Trash.

## How it works

Keep Screen On is a standard power assertion, the same thing `caffeinate -d` uses.

Assertions cannot override the lid. The one setting that can is `pmset disablesleep`, and it needs root. It also stays in place after the process that set it is gone, so an app that crashes at the wrong time leaves a Mac that never sleeps again. Awake Anyway therefore treats it as a lease:

- A small root helper holds the setting. It accepts two requests, *hold* and *release*, and takes no paths, commands or values.
- The app has to renew the lease every few seconds. If it quits, crashes or hangs, the helper turns sleep back on.
- The helper leaves a mark on disk before it changes the setting. If the Mac loses power, the next start finds the mark and cleans up.
- If another tool had already disabled sleep, Awake Anyway leaves that setting alone when it finishes.
- The helper only talks to an app with Awake Anyway's identifier that is signed by the same developer. macOS checks this on every connection.

Agent detection reads the status Claude Code keeps for each session in `~/.claude/sessions`. It also checks processor time used by Claude Code, Codex and their child processes. Lid mode ends after ten quiet minutes by default. The app reads no transcripts and installs no hooks.

Two lid settings are off by default. **Turn On Lid Mode When Agents Work** starts lid mode when it detects work, but only with the lid open. If you turn lid mode off yourself, it stays off until the agents are done. **Stay Awake 1 Hour for Your Answer** gives you an hour, not ten minutes, when Claude Code stops to ask you something.

The app has no analytics, account or update check. It makes no network connections while phone notifications are off, except when you ask it to send a test. Phone notifications send the short messages described below to ntfy.sh, a third-party service that sees your IP address and channel name.

Two features rely on private macOS calls, because there are no public ones: setting the brightness of the built-in display, and locking the screen. If Apple removes them, those two features stop and the rest carries on.

## Phone notifications

Phone notifications are off by default. To turn them on, choose **Always** or **Only with the Lid Closed** under Settings > Phone Notifications. Install the free ntfy app on your iPhone or Android phone. In **Set Up Phone…**, copy the channel name or scan its QR code, then subscribe on your phone using ntfy.sh as the server. Click **Send Test** to check that the phone receives a notification.

The app can tell you when each Claude Code session finishes, when Codex finishes, when Claude Code has waited 15 seconds for an answer, or when low battery or heat pauses lid mode. While Codex stays open, or while a Claude Code session has a child agent running, it needs ten quiet minutes before the app considers it done. The app detects builds and downloads only when an agent runs them.

Keep the channel name private. Anyone who knows it can read the messages. By default the app sends fixed messages without project names or text from your work. If you turn on **Show Session Names** under Settings > Phone Notifications, the project folder name and session name are included and sent through ntfy.sh.

## If your Mac will not sleep

`pmset -g | grep SleepDisabled` shows the setting. If it says 1 and nothing should be holding it, turn it off by hand:

```sh
sudo pmset -a disablesleep 0
```

## Other apps

There are many good ones, and one of them may suit you better:

- [KeepingYouAwake](https://github.com/newmarcel/KeepingYouAwake) if you never close the lid.
- [Amphetamine](https://apps.apple.com/app/amphetamine/id937984704) for triggers and schedules.
- [ClamDown](https://github.com/delef/ClamDown) for the same kind of lid mode with fan control on Apple Silicon.
- [Insomnia](https://github.com/krishhgg/Insomnia) and [Adrafinil](https://github.com/kageroumado/adrafinil) for more agent features, on macOS 26 or later.

## Build it yourself

You need Xcode 26 or later.

```sh
swift test
Scripts/build-app.sh
```

The app ends up in `build/`. Lid mode needs a build signed with a Developer ID or Apple Development certificate, because macOS only installs helpers from signed apps. Without one, only Keep Screen On works.

The decisions live in [`Policy.swift`](Sources/AwakeCore/Policy.swift) and the lease in [`SleepLease.swift`](Sources/AwakeCore/SleepLease.swift). Neither touches the system, so both are covered by tests.

## License

[MIT](LICENSE)
