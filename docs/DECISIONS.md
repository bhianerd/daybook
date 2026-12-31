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
