# Phase 1 battery test (about 3 hours on the Series 6)

1. Charge the watch, take it off the charger, open Daybook, tap **Battery test**.
2. **Step 1, an hour:** pick "1. All audio, Low Power on". Turn on Low Power Mode in Control
   Center. Tap Start. Wrist down, screen off, live normally.
3. **Step 2, an hour:** pick "2. Speech only, Low Power on". Recording carries on.
4. **Step 3, an hour:** pick "3. Speech only, Low Power off, Always On off". Turn Low Power Mode
   off, and Always On off in Settings > Display & Brightness, to see what keeping heart rate and
   the other background health features costs.
5. Tap Pause. The Battery test screen shows drain per hour for each step.
6. Put the watch on its charger with Daybook open. The log (and audio) moves to the iPhone app;
   share the log from there.

Calls and Siri during the test are useful: the log records whether recording came back on its
own (Apple's engineer says it can't from the background; another app claims it can).

## What the log records
Every 5 minutes: battery %, charging state, Low Power Mode, mode and engine. Plus every chunk
written (length and size), gaps where audio stopped arriving, interruptions, resume attempts and
whether they worked, app phase changes and settings changes. No audio and no words.

## Rough expectation (not measured)
Auday's developer reports about 12.5 hours of recording with 49% left on a Series 11, about 4% an
hour ([smartwatchlife.jp](https://www.smartwatchlife.jp/99056/)). A Series 6 with an older battery
could use roughly twice that. The point of the test is to replace this guess with numbers.

## Deciding
- About 6 hours of recording within the battery's day: keep recording on the watch.
- Much less: record on the iPhone and keep the watch as a remote (Phase 1 recommendation).
