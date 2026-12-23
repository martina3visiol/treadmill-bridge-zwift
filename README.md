# Treadmill Bridge

A small macOS app that sits between a Bluetooth treadmill and Zwift, and can run structured workouts on the treadmill for you.

- **Bridge:** it connects to the treadmill over Bluetooth (FTMS) and shows it to Zwift as a virtual treadmill, so Zwift gets your real speed and incline.
- **Workouts:** it runs a workout by setting the belt speed and incline interval by interval, with a countdown, sounds before each change, pause/resume and skip.
- **Intervals.icu (optional):** it reads your planned running workouts, can save new or edited ones back, and keeps your pace zones to colour the workout profile.
- **Free run:** a read-only mode that shows the treadmill's live numbers (distance, time, pace, speed, incline, heart rate) and records the activity without sending anything to the treadmill.
- **Recording:** it writes a FIT activity file of what the belt actually did, so the session survives even if Zwift fails.

> **Safety.** The app can start and move the belt. It only does so when you press Start, and the Stop on the treadmill console always works. Use it at your own risk, stand on the side rails while the belt starts, and test with the belt empty first.

## Requirements

- A Mac with macOS 13 or later and Bluetooth.
- The Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.
- A treadmill that speaks the standard Bluetooth Fitness Machine Service (FTMS) and advertises a name starting with `FS-`. Other FTMS treadmills may work if you relax the name filter in `App/Link.swift`.
- Zwift on another device (phone, tablet or computer) if you want the bridge.

## Download

A ready-made DMG is attached to each [release](../../releases/latest). Open it, drag **Treadmill Bridge** to Applications and open it with right-click → Open the first time: the app is not notarized by Apple, so macOS warns about an unidentified developer. If you prefer, build it yourself (below).

## Build and install

```sh
./build.sh
```

This produces `.build/app/Treadmill Bridge.app` and a DMG next to it. Copy the app to `/Applications` and open it. It is signed ad hoc (or with a local certificate named `Treadmill Bridge Local Signing` if you created one, which stops the Keychain asking again after each build) and is not notarized, so on first launch use right-click → Open.

The bundle identifier defaults to `app.treadmillbridge`. To use another one, create a `.build.local` file (not committed) containing `BUNDLE_ID="your.identifier"`.

macOS asks for the Bluetooth permission on first launch.

## First use

1. Switch the treadmill on and wake it. In the treadmill pill at the top, open the list and choose your treadmill. The dot turns green when it is connected.
2. Open **Name and limits…** to give it a nickname and set the speed range and maximum incline the app may command. The values the treadmill reports are offered as the suggestion.
3. For Zwift: pair the device that shows up under this Mac's name (the virtual treadmill) as your treadmill or speed source.
4. Load a workout (a preset, one from Intervals.icu, or one you write in the editor) and press Start.

### Free run

**Free run** (above the workout list, needs the treadmill connected) only reads the treadmill: no command is ever sent, so you start, stop and set the belt from its console. The activity begins when the belt first moves, the clock counts only while it moves, and **END ACTIVITY** closes the recording and writes the FIT file without touching the belt. Click the **Avg pace** cell (the RESET chip) to zero the average from that moment; the totals stay, the cell shows when the average started, you have 3 seconds to undo, and a lap is added to the FIT file. If the treadmill stops sending data the screen warns you, the clock keeps going and the app reconnects by itself.

### Disconnecting on purpose

A treadmill accepts one Bluetooth connection at a time, so while the app holds it, your phone cannot see it. Open the treadmill pill and choose **Disconnect…** to let it go; **Connect** takes it back. The button is disabled while the belt is moving.

### Intervals.icu

Open **Settings** and enter your athlete ID and an API key (Intervals.icu → Settings → Developer Settings). The key is stored in the macOS Keychain and the ID in the app's preferences. Neither is written to a file or the log. Intervals.icu does not understand km/h, so the app always writes paces, distances in km or metres, and incline as `i10p`.

### Workout text

Workouts use the Intervals.icu text syntax, for example:

```
Warm-up
- i01p 2km ramp 6:00-5:00 Pace

Main set
7x
- i01p 0.2km 4:45 Pace
- i00p 0.8km 5:40 Pace
```

The incline (`i01p` = 1 %) goes at the start of the step, so Intervals.icu keeps it as the step's note. Distances are written in km (`0.2km` for 200 m); only a length that is not a multiple of 100 m uses `mtr`, because `m` means minutes in Intervals.icu text. The app writes workouts in exactly this form.

## Where things are kept

- Log: `~/Library/Logs/Treadmill Bridge/bridge.log`
- Workouts saved on this Mac and backups of text replaced on Intervals.icu: `~/Library/Application Support/Treadmill Bridge/`
- Treadmill nicknames and limits, units, the chosen treadmill: the app's preferences.

## Tests

```sh
swiftc -swift-version 5 Workout.swift Fit.swift WorkoutText.swift Tests/main.swift -o /tmp/treadmill-tests && /tmp/treadmill-tests
```

## Credits and licences

- Code: MIT, see `LICENSE`.
- The seven-segment display font is [DSEG](https://www.keshikan.net/fonts-e.html) by keshikan, under the SIL Open Font License 1.1 (`Fonts/DSEG-LICENSE.txt`).
- The countdown sounds (`Sounds/`) and the icon (`Icon/`) are part of this project and covered by the same MIT licence.
