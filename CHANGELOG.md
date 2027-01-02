# Changelog

## 0.13.0 (build 16)

What to Test: Recordings now go to your NAS as normal audio files, in a folder for each day with the time in the name (for example 2027-01-01/14-05-32_UTC-0600.m4a), so you can play them from any device that opens the daybook folder. There's no recording key any more: no key warning and no Pair your PC. Recordings an earlier build locked are turned into normal files by the iPhone by itself the next time it uploads (on the charger, or Send to the NAS now in Settings > NAS); each one is checked on the NAS before the locked copy is removed. Also fixed: a wrong password could show as Connected after Send to the NAS now with nothing waiting.

## 0.12.0 (build 15)

What to Test: The iPhone's home screen now shows your recordings on the NAS too, by day, and plays them (it fetches and unlocks each one with the iPhone's key). After a recording goes to the NAS, the iPhone keeps its copy for 7 days so it plays right away; Settings shows how much space that takes. If your recording key might not survive losing the iPhone, the home screen says so: tap "iCloud Keychain is on" once you've checked, or pair your PC for a second copy. Short clips show one time instead of "8:00 AM to 8:00 AM". The NAS line in setup is no longer cut off, and the watch's Start/Stop button is smaller so the line under it fits.

## 0.11.0 (build 14)

What to Test: A simpler Daybook. On the watch: one big Start/Stop button with what it's doing under it, Send to iPhone, and Keep this conversation only while recording; everything else is in Settings, with the battery test under Testing. On the iPhone: your recordings by day, in stretches of time (tap one to play it), with one line on top saying whether everything is saved to your NAS. Settings is behind the gear. When you open the iPhone app after updating, a short setup shows only what's left: try the watch once (record a few words, tap Send to iPhone, then play it right there). Settings > Run setup again shows all of it.

## 0.10.1 (build 13)

What to Test: The NAS now works on its own, with no PC. Open Daybook on the iPhone: it makes its own recording key, checks the NAS sign-in and shows "Connected: recordings go to the NAS while the iPhone charges", or the plain reason it can't sign in (wrong password, folder not found, or Tailscale off). Under it you see how many recordings are on the iPhone waiting and how many have gone to the NAS. Tap Send to the NAS now to send without the charger. Your PC is only needed later for transcripts: Pair your PC on the NAS screen gives a one-time code for it.

## 0.10.0 (build 12)

What to Test: Daybook now records whenever the watch is off its charger, at any hour, and turns the mic fully off within about 10 seconds of going on the charger. Open Daybook (or tap the widget) off the charger and it starts with no tap. If you turn it off, it stays off until you turn it on. Recording hours are now optional and off. If the watch is off the charger and not recording, you get one reminder to tap (it can come 15 minutes to an hour or more late; see the notes). Tap Send to iPhone on the main screen any time: it saves what's in memory first, keeps recording, and shows "12 of 40 copied", then "All copied". The iPhone has Send to iPhone now too. Ask Siri or Shortcuts to "Start Daybook".

## 0.9.0 (build 11)

What to Test: On the iPhone, tap Listen to recordings to hear what the watch saved, newest first. Tap one to play; it carries on into the next one, and plays through the speaker even with the ringer off. The watch face widget is now just a Daybook button that opens the app, with no recording light or timer (you may need to add it to your face again). The battery test summary now covers only your latest run, skips steps too short for the watch's battery readings, and gives one combined figure.

## 0.8.2 (build 10)

What to Test: Battery test results now reach the iPhone. Put the watch on its charger near your iPhone and open Daybook on the watch: the results go over by themselves, or tap Send results to iPhone on the Battery test screen. On the iPhone's NAS screen, type the password and tap Save: it says "Password saved". Connect now says "Waiting for your PC's key" if the NAS sign-in works but your PC hasn't shared its key yet. This build also has calendar, workouts and photo times from builds 8 and 9, which Apple turned back over a missing Health note.

## 0.8.1 (build 9)

What to Test: Fixes from code review. After the battery test, normal recording goes back to your usual setting (stopping during the first two steps could leave it saving nothing). Settings are locked while the test runs. Confirmations no longer look like warnings. On the iPhone, connecting to the NAS now shows the PC's code and waits for you to tap The codes match before anything uploads, and changing the NAS address asks you to connect again. Uploads stop if you unplug the iPhone. Kept conversations stay protected on the watch until their audio has reached the iPhone.

## 0.8.0 (build 8)

What to Test: Open Daybook on your iPhone. It asks once for everything it uses: location (choose Always), calendar, Health (workouts) and photos. Say yes to each. The Day context section then shows the last day it saved. Your day log gets your calendar events, workouts and the times you took photos (never the photos themselves), locked to your PC's key with the audio.

## 0.7.0 (build 7)

What to Test: The iPhone app can now note the places you spend time at, for your day log. Open Daybook on the iPhone, allow location, and choose Always when iOS asks. Go somewhere for 15 minutes or more, then check the Places line in the app shows the last place. Places go to your NAS with the audio, locked to your PC's key, and your PC adds a Places section to the day's transcript.

## 0.6.0 (build 6)

What to Test: Daybook now keeps recording hours, 8 AM to 11 PM to start (change them in Settings, Recording hours). At 8 AM the watch shows a Start Daybook reminder: tap it, or just open the app, and recording starts with no other tap. It stops by itself at 11 PM or when the watch goes on its charger (up to 5 minutes later). If you pause by hand, it stays off until the next day's hours. The battery test also works in Low Power Mode now: it labels the run as a Low Power run instead of asking you to turn it off.

## 0.5.0 (build 5)

What to Test: The battery test now runs itself. On the watch, open Daybook, tap Battery test, then Run the whole test. It goes through steps B to E on its own, about 35 minutes each (about 2 hours 20 minutes), never stopping the microphone, then stops and taps your wrist. Keep the watch on your wrist and off the charger. When it's done, put the watch on its charger near your iPhone, open Daybook on the iPhone and share the battery test summary.

## 0.4.0 (build 4)

What to Test: The iPhone app can now send recordings straight to your NAS while it charges. Open Daybook on your iPhone, tap NAS, enter the NAS folder address, user name and password, and tap Connect. Check that the PC key code matches the one your PC printed. Recordings are locked to your PC's key before they leave the phone. The watch also keeps a "not saving" warning on screen if a save fails.

## 0.3.0 (build 3)

What to Test: Tap Keep this conversation on the main screen during a talk you want to save. It marks 15 minutes before and after, and your PC keeps those recordings past the 30-day delete; the mark goes to your iPhone with the audio when the watch charges. Battery numbers no longer count time when a call or Siri had stopped the mic, a failed save now shows on screen, and Delete removes audio that was still being written.

## 0.2.0 (build 2)

What to Test: Add the Daybook widget to a watch face or the Smart Stack (touch and hold the face, Edit, then Complications). It shows Recording with a running timer, or Paused. Start and pause in the app and check the widget follows within a few seconds. The app also has a new look: coral while recording, mint while paused.

## 0.1.0 (build 1)

What to Test: the 3-hour battery test. Open Daybook on your watch, tap Battery test, pick step B
and tap Start. Every 35 minutes or so move to the next step, through F. Keep the watch off the charger and your
wrist down; calls and Siri are fine (they test the auto-resume). Then put the watch on its charger
with Daybook open and share the log from the iPhone app.
