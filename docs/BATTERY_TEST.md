# Phase 1 battery test (about 3 hours on the Series 6)

The steps match the WatchBench app's tests B to F, so results can be compared. Do each for about
35 minutes, wrist down, off the charger, Always On display as you normally have it.

1. Charge the watch, take it off the charger, open Daybook, tap **Battery test**, tap Start.
2. **B. Mic on, nothing saved:** the cost of the mic alone.
3. **C. Mic + speech check, nothing saved:** adds the speech check every half second.
4. **D. All audio saved:** continuous AAC at 24 kbps.
5. **E. Speech only saved:** the default mode.
6. **F. Speech only, Low Power on:** turn on Low Power Mode in Control Center.
7. Tap Pause. The Battery test screen shows drain per hour for each step.
8. Put the watch on its charger with Daybook open. The log (and audio) moves to the iPhone app;
   share the log from there.

Switching steps doesn't stop the recording. WatchBench's test A (idle, no mic) can't run in
Daybook: without the mic, watchOS suspends the app and it can't log.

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
