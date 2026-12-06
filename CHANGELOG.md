# Changelog

## 1.23 — 7 December 2026
- Off and wake now interrupt each other instead of waiting (owner, 7 Dec: a quick on/off took so long that
  Screen Off had to be stopped):
  - **Wake during switch-off** (the wake key while the lights are still going dark): the lighting step stops at
    once and the screens come back. Until 1.22 the switch-off finished first (about 20 s with agent-desktop),
    went into standby and only then woke. Lights that were already switched off come back as in a normal wake
    (after sign-in when Windows locks on wake).
  - **Off during the wake's lighting restore**: the restore is stopped with its child processes (desktop-flows,
    agent-desktop, the UIA host) and the switch-off starts at once; 1.21-1.22 waited up to 120 s. A system whose
    restore was still held for sign-in is simply kept dark, so a quick re-off costs nothing there. A recovery
    run of the ASUS lights is stopped the same way.
  - The wake's leftover timers (lifting the covers, watching the restore) are stopped when off takes over.
- When a flow is cancelled, the Armoury worker now ends the whole process tree (no orphaned agent-desktop call).
- New `Install-Shortcuts.ps1`: "Screen Off" (starts it and opens Settings) and "Desktop Flows Studio" in the Start
  menu (folder "Screen Off") and on the Desktop; `-Remove` undoes it.
- Offline suite PASS (lighting-set 30 checks, incl. take-over, keep-dark, held-restore and wake-cancel cases).
  The interrupt paths are not yet tried on hardware (written while the owner slept; screens stayed off).

## 1.22 — 2 December 2026
- New: Armoury Crate's controls can be pressed by agent-desktop with the built-in UI Automation as fallback.
  `[Aura] Engines=agent-desktop,uia` plus `FlowsCli=` (desktop-flows from the paras-lehana/agent-desktop fork)
  makes the worker run the `armoury-select-effect` flow for the effect; it keeps its own window handling and
  falls back to the built-in path if the flow cannot run or fails. `Engines` is read at every lighting change,
  so the desktop-flows studio can switch it without a restart. Default stays `uia` (nothing else needed).
- The Dark step may take up to 90 s (was 45 s) and a restore worker is ended after 120 s (was 60 s); an
  off right after a wake waits up to 120 s for a running restore.
- Tested on the owner's PC (lighting only, screens on): Dark 19.0 s and restore 11.4 s with every step by
  agent-desktop; with agent-desktop unavailable every step fell back to UI Automation (10.1 s / 3.5 s).
  Offline suite PASS including 10 new engine-settings checks. A full off/wake cycle is not yet run.

## Notes — 19 November 2026 (no code change)
- Compared the Armoury Crate automation with agent-desktop 1.3.1 on real hardware; Screen Off keeps its own UI
  Automation code. Write-up: [research/2026-11-19-agent-desktop-vs-uia.md](research/2026-11-19-agent-desktop-vs-uia.md).
  The version before the study is tagged `v1.21`.

## 1.21 — 6 November 2026
- Fixed: pressing off within seconds of a wake left the lights on while the screens went off. The previous
  ASUS/Corsair restore was still running, so both lighting systems were skipped ("previous worker is still
  restoring") and only the display was switched off (6 Nov 01:29:00, 3 s after a wake). Off now waits up to
  60 s for that restore behind the covers, then switches the lights off as usual (Esc still cancels).
  New offline tests cover the wait, the 60 s limit and Esc.
- New [REGRESSION-CHECKLIST.md](REGRESSION-CHECKLIST.md): every past problem with the check that proves it
  is still fixed; the full list is run after any change and unrun physical checks are reported.
- Correction to 1.20: its note that the Corsair hand-back "worked" only means iCUE accepted the SDK
  release. What the K100 shows afterwards is whatever iCUE profile is active; on 4-6 Nov that was the
  "Lights Off" profile, so the keyboard stayed dark. Select your normal profile in iCUE; Screen Off does
  not switch iCUE profiles.

## 1.20 — 1 November 2026
- Fixed: the 1.19 empty-window recovery did not work on hardware. Closing the empty Armoury Crate window
  left its UI process alive, the relaunch reused it and the restore failed again after 40 s ("control
  unavailable"). When the window survives its close request the worker now ends the `ArmouryCrate` UI
  process (not the services) so a fresh one starts. Checked by hand: after ending that process the same
  restore selected Breathing in 8 s.
- (Corrected in 1.21: the Corsair release only returns control to iCUE; it does not choose a profile.)

## 1.19 — 1 November 2026
- Fixed: neither the ASUS lights nor the K100 came back after a wake where Windows locked the session.
  - Armoury Crate: its parked window could be open but empty after a lock (only the title bar was
    exposed, so "Lighting & Aura Sync" never appeared and the restore failed after 47 s). The worker now
    detects an empty window within 4 s, closes it and relaunches Armoury Crate.
  - A failed restore leaves `logs/aura-restore-pending.txt`; Screen Off puts the lights back the next
    time the desktop is unlocked (and at startup) instead of leaving them on Dark.
  - Corsair: iCUE drops our control and pauses its SDK the moment Windows locks ("Lightings source is
    nullptr", "Removing connection"), so releasing during the lock left the K100 on its last black frame.
    The hand-back now waits for sign-in, black-frame failures during the lock no longer end the worker,
    and if the session was interrupted the worker reconnects, re-acquires and releases so iCUE re-applies
    your lighting (new `-Nudge` mode does just the hand-back).
- Not yet exercised on hardware: written from the 1 Nov logs while the owner slept.

## 1.18 — 27 October 2026
- Fixed: ASUS lights stayed on Dark after wake whenever Windows locked the session around the
  release. Armoury Crate's restore drives its own UI, which Windows does not allow on a locked
  desktop ("control unavailable"). Windows locks about a second after wake (lock-on-wake) or can lock
  by itself while the screens are off, so the restore failed in both cases.
- The Armoury Crate restore is now held while the session is locked or about to lock, and runs
  about 1.5 s after sign-in. Systems that need no UI (Corsair, OpenRGB, Dynamic Lighting) still
  restore immediately; if Windows does not end up locked, nothing waits.
- The Dark step may take up to 45 s (was 20 s): a cold Armoury Crate start needs up to ~15 s.
- Fixed a missing `global` that kept the lock flag local to the session handler.

## 1.17 — 26 October 2026
- Fixed: the utility could die during a blackout and leave the screens on. While the monitors flapped
  (repeated sleep/wake) the display-standby request timed out; that timeout was treated as fatal, the
  error handler restored everything (screens on, Armoury Crate launched) and exited.
- Display power requests now never throw: our own window is tried first (no dependence on the
  shell), then the shell window, with a 1.5 s limit; a failure is retried every 2 s.
- After startup an unexpected error is logged (with line number) and the utility keeps running in
  its current state instead of exiting and changing the display state.

## 1.16 — 25 October 2026
- Fixed: maximized windows (all VS Code windows) were not put back on their screen. Windows keeps a
  maximized window's restored rectangle when it moves it to the other monitor, so the old
  "did it move?" check, which compared that rectangle only, saw no change. The monitor each window is
  on is now saved and compared, and a maximized window is restored onto its monitor and re-maximized.
- Reproduced with a live test: a maximized window pushed onto the primary screen the way Windows
  does it was reported "not moved" by the old check and is now returned to the secondary screen.

## 1.15 — 24 October 2026
- Waking no longer waits for the lighting restore. The restore is fired first and runs in the
  background; the screens come back as soon as no lighting app window can show (normally under a
  second). The Armoury Crate window is moved far off-screen the moment it exists and closed at the
  end of the restore. A problem found afterwards is reported in a notice and the tray.
- Windows locks as soon as the screens are back, instead of after the lighting finished.
- Turning off is unchanged: covers and the input block make the screens look off at once, the
  lighting work happens behind them, and real display standby follows (Armoury Crate cannot work
  during standby).
- Live test: window parked at -32000,-32000 from 38 ms after it appears; restore 2.1 s, window closed.

## 1.14 — 24 October 2026
- Fixed: after a long sleep the ASUS lights were never restored and Armoury Crate stayed open. The
  worker closed Armoury Crate right after selecting Dark; relaunching it from cold took ~11 s (its
  navigation alone needs ~6 s) and the 12 s limit ended the restore mid-way, leaving Dark selected.
- Armoury Crate is now left open (hidden behind the covers) after Dark and closed as the last step of
  the restore. Cold-start allowances are generous (window 40 s, supervisor 60 s, screens wait up to
  65 s) and every step is logged. New `-RestoreOnly` worker mode restores the effect on its own.

## 1.13 — 23 October 2026
- Fixed: ASUS lighting stayed on in 1.12. Armoury Crate builds no UI while displays are in standby,
  so the Dark effect could not be selected and its launch woke the displays (grey flash, monitor
  source banner). Now black covers go up at once (the screens look off), lighting and apps are
  handled behind them with the display still powered, and only then does real standby start. On
  wake the display powers up behind the covers, lighting is restored, then the covers lift.
- New: window positions are saved before standby and put back after the screens return (and again
  after sign-in). DisplayPort monitors disconnect while asleep and Windows moves their windows to
  the remaining screen. Only moved windows are touched; maximized windows return maximized.
- If every lighting system fails, the screens still go off; the problem is reported after wake.

## 1.12 â€” 23 October 2026
- Turning off now starts with the screens (covers, input block, Windows standby); lighting and its
  apps are switched off afterwards, out of sight. Pressing the wake key during that step stops it.
- Waking now restores lighting and closes the apps while the screens are still dark; the screens
  come back only afterwards. A lighting system interrupted mid-switch is still waited for.
- The notice has no Cancel button; **Esc is the only cancel**. It works until the lights have finished
  switching off, restoring lights then screens without locking. The wake key is a plain wake.
- Emergency exit and shutdown finish the same sequence synchronously.

## 1.11 â€” 22 October 2026
- Corsair SDK version fix (23 Oct): iCUE 4.33 speaks SDK protocol 4.0.12 and rejected the 4.0.84
  client ("handshake failed", shown as state 4). The worker now uses SDK 4.0.48 with iCUE 4 and
  4.0.84 with iCUE 5; `Get-CorsairSdk.ps1` fetches both. K100 verified on hardware.
- Settings > Lighting: switch each lighting system on or off independently (ASUS Aura, Corsair
  iCUE, OpenRGB, Windows Dynamic Lighting) and choose which Corsair device types to control.
  Aura and Corsair run together; OpenRGB and Dynamic Lighting run alone.
- New Corsair worker using the official iCUE SDK: exclusive lighting control, black every 2 s,
  released on wake so iCUE restores its own profile. Clear messages when iCUE is closed, its SDK
  is off, or the session is locked or remote.
- A system that cannot be reached is skipped and reported after wake; the rest still go dark.
- "Check ticked systems" runs in the background and never changes colours.
- Workers that do not release within 12 s of wake are ended so vendor services restore lighting.
- Portable setup: AutoHotkey is found automatically, `Get-CorsairSdk.ps1` fetches and verifies the
  iCUE SDK, `Install-Startup.ps1` adds a sign-in shortcut, fresh installs start display-only.
- Settings window fits 1080p at 150% scaling.

## 1.10 â€” 21 October 2026
- Black covers go up before the lighting change, hiding Armoury Crate; it is closed after each
  change. Wake allows 15 s for lighting before skipping the automatic lock.

## 1.9 â€” 21 October 2026
- After wake, checks every monitor came back and shows a notice naming any that did not.
- `recovery/` tools for a Samsung Odyssey G7 left off by a DDC power command.

## 1.8 and earlier â€” 19 October 2026
- Windows display standby with input suppression, wake key, emergency exit, tray icon and
  settings, lock after recovery, and ASUS Aura via Armoury Crate's Dark effect.
- The original 1.0 used DDC/CI power-off; it was withdrawn after it left a monitor unreachable.
