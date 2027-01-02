# Decisions

Short records of choices and why.

## Phase 1: watch recorder (2026-12-30)

### The mic never restarts in the background
An Apple engineer: "Recording cannot be resumed when the app is in the background on watchOS. It
must be a user-initiated event while the app is in the foreground. (Recording can then continue
once the app moves to the background.)" ([forum](https://developer.apple.com/forums/thread/750432)).
So chunks are cut in memory, never by stopping and starting the mic. For the same reason the mic
can't be duty-cycled (sampled every few seconds while quiet): turning it back on would be a
background start. Speech-only mode keeps the mic open and skips encoding and writing silence.
Third-party apps can't use the low-power "Hey Siri" listening hardware.

### After a call or Siri
We try to restart at once anyway and log whether it worked (Auday claims an automatic restart
without a workout session; the mechanism isn't public). If it fails: a haptic and a notification,
and the app restarts recording as soon as it is opened. We also ask the system not to interrupt
us for alerts (`setPrefersNoInterruptionsFromSystemAlerts`).

### Speech check: one cheap state while quiet
A second opinion (Codex) suggested three states: deep quiet with a check every 250 to 500 ms,
"possible speech" with checks every 20 to 30 ms, and conversation with full encoding. The gate
here already checks every 500 ms while quiet and keeps a 2 s pre-roll, so the first words aren't
lost; a faster middle state would add CPU work without changing what gets saved. Encoding only
runs while the gate is open. The battery test steps mirror WatchBench's B to F for comparison.

### Engine, not workout session
AVAudioEngine tap, 16 kHz mono, our own RMS speech gate every 0.5 s (no per-buffer work), AAC at
24 kbps written in batches every 90 s on a low-priority queue. No workout session and no
heart-rate sensor to stay alive: they cost battery and add fake workouts to Health. The System
recorder engine (AVAudioRecorder, new file per batch) is there to compare drain, and to see
whether watchOS lets it start a new file in the background.

### Sync on the charger only
No radio use during the day. WatchConnectivity file transfers run when the watch is charging;
each chunk is deleted from the watch once the iPhone has it. Unsent chunks on the watch are
deleted after 30 days.

### Watch app inside an iPhone app
Phase 4 needs iPhone screens, so the watch app ships inside a small iPhone app from the start
(bundle `com.abhikamboji.daybook`, watch `...daybook.watchkitapp`), and can still run on its own.

## Watch face widget shares state through the keychain, not an App Group (Dec 31, 2026)
The widget runs in its own process and needs to know whether Daybook is recording and since when.
An App Group would need an identifier registered on the Apple developer site, which Apple's API can't do.
Every provisioning profile already allows keychain groups under the team prefix (KDH8H294B2.*), so the app
and widget share one tiny keychain item instead. The app reloads the widget only when recording starts or
stops; the timer counts on its own, and a heartbeat every 5 minutes lets the widget say "Check Daybook" if
the app was closed while recording. That keeps its battery cost near zero.

## Look: Apple's watchOS design language, no third-party kit (Dec 31, 2026)
Abs asked for a popular design system. The big ones on GitHub (Material, shadcn, Kiwi's Orbit, IBM Carbon)
target the web, Android or iPhone and don't fit a 44 mm screen. The best-looking watch apps follow Apple's
own watchOS design: SF Pro Rounded, SF Symbols, full-screen tinted backgrounds (containerBackground) and
round tinted icons, as in jordansinger/SwiftUI-Kit's watchOS samples. Daybook uses that with one accent per
state (Shared/Theme.swift), so it looks native and stays cheap to draw.

## Recording hours instead of always on (0.6.0)

Abs wants recording to follow when he wears the watch, not run forever. watchOS gives apps no public on-wrist signal, and an app can't start the microphone unless it's on screen. So: a daily window (default 8 AM to 11 PM) with a tap-to-start reminder at the start time; opening the app inside the window starts recording with no tap; recording stops by itself at the end of the window or when the watch goes on its charger (the one reliable "off the wrist" sign an app can see). Stops are checked with the 5-minute battery reading, and only on a change, so a recording started by hand outside the hours keeps going. A pause by hand holds until the next window. The decisions live in DaybookCore (RecordingHours, AutoRecording) with unit tests. The one-tap battery test labels the run as Low Power when Low Power Mode is on, instead of asking him to turn it off.

## Places from the iPhone (0.7.0)

For day-log context, the iPhone logs visits with Core Location's visit monitoring (low power, no continuous GPS) and names them with Apple's reverse geocoder. Each visit is a small JSON file sealed to the PC's key with the audio and uploaded to `places/<day>/` on the NAS; the PC pipeline adds a Places section and deletes place files after 30 days. Coordinates are rounded to about 10 m. Text messages aren't added here: his Notion journal already includes his iMessages, and the diary step builds on the journal.

## Calendar, workouts and photo times (0.8.0)

On first open the iPhone app asks for location, calendar, Health (workouts only, read) and photos together, per Abs's ask-everything-up-front preference. Once a day (and on each open) it writes `context-YYYY-MM-DD.json` with event titles/times/locations, workout type and length, and photo creation times only, sealed to the PC's key and uploaded with the audio. HealthKit needs an entitlement, so the iPhone app now has `Phone/DaybookPhone.entitlements`, and the cloud upload workflow turns on the HealthKit capability for the App ID.

## Plain widget, playback, honest battery summary (0.9.0)

Abs didn't want the widget to show recording state or a timer, so it's a Daybook button that opens the app; the keychain-shared status is gone. The iPhone gets a Listen screen to play recordings still on the phone (ones sent to the NAS are locked to the PC's key). The first battery test showed 0.0% an hour for two steps next to 8% for others: the watch reported its battery in 5-point steps, so 35-minute steps mostly measure whether a step change happened to land inside them. The summary now covers only the latest one-tap test, says "too short to measure" when a step used less than one battery step, and adds a pooled rate with its margin.

## The charger decides, Send to iPhone any time (0.10.0)

Abs wants it to record whenever the watch is off the charger unless he turned it off, with the mic fully off on the charger. We considered keeping the mic running on the charger and throwing the audio away, so it could start saving again with no tap (watchOS won't start the mic from the background), but he wants the mic off on the charger, so that was dropped. Now: opening the app off the charger starts recording at any hour; turning it off by hand sticks until he turns it on (replaces "until the next window"); recording hours are optional and off by default (earlier saved hours are turned off once on update). watchOS has no charger notification, so while recording the app reads the battery state every 10 seconds (a property read, no measurable cost) instead of waiting for the 5-minute reading. When it's not recording, the app asks watchOS for a background refresh every 15 minutes; if the watch is off the charger, not recording and not turned off by hand, it posts one reminder per time off the charger. watchOS decides when refreshes run: Apple documents up to four an hour for an app with a complication on the active face, fewer without one, and Low Power Mode cuts background work further, so the reminder can be 15 to 30 minutes late at best and an hour or more at worst, or skipped. If the system stops the mic and it can't restart, a notification says so and tapping it starts recording again.

Send to iPhone works on or off the charger: while recording it takes the batch held in memory (Pipeline.flushNow keeps the speech gate and the mic running, so there's no gap), writes it, then queues every clip. Transfers the system still holds from before a relaunch are skipped, the iPhone replaces a file it already has, and the watch deletes a clip only after the iPhone confirms it saved it, so a double tap or a dropped connection neither duplicates nor loses a clip. Progress goes to the watch screen and to the iPhone through the application context. The iPhone's button sends a message when the watch is reachable and otherwise queues the ask for when Daybook next runs on the watch. Sends off the charger are logged so the battery summary can say its figures may read a little high. A Start Daybook App Intent (with an App Shortcut, so it appears in Shortcuts and Siri with no setup) opens the app and starts recording.

## The NAS works without the PC; sign-in shown on its own (0.10.1)

After saving the NAS password the main screen still said "Not set up", because "set up" meant having the PC's key, and the footnote was overwritten by every upload attempt. Abs also wants the NAS to be independent of his PC. So the iPhone now makes its own X25519 recording key (RecordingKey.swift): the private half is a synchronizable keychain item, so with iCloud Keychain on it survives a lost or replaced iPhone (end-to-end encrypted by Apple); with it off, the key is on this iPhone only until the PC is paired. Uploads only need the public half, and nothing is sealed until the key is saved and read back. Set up = address, user name, password and key; the "Connect and get the PC's key" and code-matching steps are gone. The sign-in is checked by itself (WebDAV PROPFIND on the daybook folder) on Save, on Check the sign-in, and on each app open until set up; the result is saved and shown as the NAS headline (NASStatus in DaybookCore, unit tested), and an upload attempt only changes it when it shows a sign-in failure or success. The main screen shows recordings waiting on the iPhone and the count sent to the NAS from this iPhone, with Send to the NAS now.

Pairing the PC (only needed for transcripts): Pair your PC writes the private key to the NAS locked with a one-time 100-bit code (PBKDF2-SHA256, 600,000 rounds, AES-256-GCM, file `daybook-key-transfer.dbkx`) and shows the code; `daybook pair CODE` on the PC opens it, keeps the key and deletes the file. The private key is never written anywhere in the clear. Playing recordings that are already on the NAS from the iPhone is next (the iPhone now holds the key, so it's possible).

The iPhone UI test runs the whole path against a stand-in WebDAV folder on the test machine (scripts/fake_webdav.py, test login only): unreachable NAS, wrong password, right password, a NAS that reports a short file (the iPhone keeps its copies), a full upload and pairing; then scripts/verify_nas_roundtrip.py opens the uploaded files with the key from the pairing file, as the PC will.

## Simpler screens and onboarding (0.11.0)

Abs found the app confusing. The watch's main screen is now the Start/Stop button with a one-word state and one plain line under it (Recording, Off, On charger, Stopped), Send to iPhone with its progress, and Keep this conversation only while recording. No internal words (chunks, engine, batch, LP) on it; warnings show only when he has to do something. Everything else is behind Settings, with the battery test, engine and write interval under Testing. The iPhone's home is the recordings on the phone grouped by day into stretches (clips within 2 minutes of each other, Stretch in DaybookCore), with one status line on top (HomeStatus) that opens the NAS screen when something needs him. Settings (gear): NAS, day log toggles, delete, Run setup again, and the battery results under Advanced. Onboarding: what Daybook does (can't be skipped), permissions asked together with a reason each, NAS sign-in tested on the spot, and a first recording from the watch played right there. Steps already done are skipped, so an update shows only what's left. Recordings already on the NAS aren't listed on the home screen yet; playing them from the NAS is next.

## Recordings on the NAS play on the iPhone; copies kept a week (0.12.0)

An automatic upload used to delete the iPhone's copy, so a recording vanished from the home screen before it had been heard. Now an uploaded recording moves to Documents/Uploaded and is deleted after 7 days (PhoneInbox.pruneUploaded); Settings shows the space used. The home screen also lists the NAS (WebDAV PROPFIND, day folders from the last 31 days) and plays a NAS recording by fetching it, opening it with the iPhone's key (NASLibrary.open, the reverse of seal, same format the PC reads) and caching it for a week. Lengths of NAS-only clips are estimated from their size until they're opened.

Key backup: the app can tell whether its key is an iCloud Keychain item and whether the PC has taken its copy (the pairing file it wrote is gone), but not whether iCloud Keychain is turned on. So the home screen warns until the PC is paired, or until he confirms iCloud Keychain is on; a key that isn't an iCloud Keychain item keeps the warning until the PC is paired.

## Plain audio on the NAS, no recording key (0.13.0)

Abs said he doesn't care much about security and asked whether the key stuff is needed. It isn't: the daybook folder is behind his NAS account and its password (kept in the iPhone's keychain), and the key brought a real risk (lose the iPhone's key, lose every recording) plus a pairing step for the PC. Recordings now go up as plain m4a files named `yyyy-MM-dd/HH-mm-ss_UTC±hhmm.m4a` (NASName): the local day and time read naturally, and the offset keeps the start exact for the PC pipeline, the 30-day delete and keep marks wherever the phone was. Day context and places go up as plain JSON under context/ and places/<day>/.

Locked files from builds 13 to 15 are converted by the iPhone (LockedConverter), one at a time after each successful upload run: fetch, open with the key, upload the plain copy, check the NAS reports every byte, then delete the locked file. A run cut off partway leaves every recording readable and resumes next time; a locked file that won't open is left alone. The key is deleted only after a full pass finds nothing locked and nothing unreadable. Nothing else was opened up: no audio or personal detail goes in the repo, and the NAS password stays in the keychain.

