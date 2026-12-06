#Requires AutoHotkey v2.0
#Warn All, StdOut
#SingleInstance Ignore
#Include InputRelease.ahk
#Include StandbyPreparation.ahk
#Include Lighting.ahk
#Include Configuration.ahk
#Include DesktopUi.ahk
#Include WakeLock.ahk
#Include DisplayPresence.ahk
#Include WindowLayout.ahk
; Windows display standby and temporary Aura control; no monitor DDC commands.
VERSION := "1.23"
; Armoury Crate is closed after each lighting change, so wake restarts it (owner, 21 Oct).
WAKE_LIGHTING_TIMEOUT_MS := 75000
mode := A_Args.Length ? A_Args[1] : ""
settings := A_ScriptDir "\settings.ini"
offHotkey := IniRead(settings, "Keys", "OffHotkey", "^!F12")
wakeKey := IniRead(settings, "Keys", "WakeKey", "Space")
wakeVk := GetKeyVK(wakeKey)
active := false
busy := false
preparationCancellation := ""
sawOff := false
unexpectedWakes := 0
displayState := -1
powerRegistration := 0
sessionRegistration := false
exitAfterWake := false
screensBefore := Map()
lightingBusy := false
recoveryPid := 0
sessionLocked := false
residentReady := false
coversLifted := true
lightingWatch := 0
standbyRequested := false
layoutSnapshot := []
layoutScreens := Map()
layoutValidUntil := 0
wakeEarly := false
wakeFinishStarted := 0
wakeGate := WakeLockGate(IniRead(settings, "Security", "LockOnWake", "1") = "1",
    Restore, LockCurrentSession, LockFailed, WakeComplete, WAKE_LIGHTING_TIMEOUT_MS)
lighting := 0
keyboard := InputHook("L0 I101")
keyboard.KeyOpt("{All}", "+S +N")
keyboard.OnKeyUp := WakeOnRelease
keyboard.OnKeyDown := EmergencyKey
InstallKeybdHook()
OnExit(Cleanup)
OnError(HandleError)
config := ScreenOffConfig.Load(settings)
noticeDurationMs := config.noticeMs
lighting := LightingSet(config)
Log("Lighting configuration: " lighting.Describe())
OnMessage(0x8020, ReloadConfiguration)
OnMessage(0x8021, ShowSettings)
if !wakeVk
    throw Error("WakeKey must be one keyboard key, for example Space or F10.")
ReleaseKeys(offHotkey, wakeKey)
Hotkey(offHotkey, TurnOff)
Hotkey("^!Esc", EmergencyExit)
HotIf((*) => busy)
Hotkey("Esc", (*) => CancelPreparation())
HotIf((*) => active)
for button in ["LButton", "RButton", "MButton", "XButton1", "XButton2",
    "WheelUp", "WheelDown", "WheelLeft", "WheelRight"] {
    Hotkey("*" button, IgnoreInput)
    if !InStr(button, "Wheel")
        Hotkey("*" button " Up", IgnoreInput)
}
HotIf()

; Observe Windows display power instead of interpreting DDC declarations as state.
powerGuid := Buffer(16, 0)
DllCall("Ole32\CLSIDFromString", "wstr", "{6FE69556-704A-47A0-8F24-C28D936FDA47}", "ptr", powerGuid)
OnMessage(0x218, DisplayPowerChanged)
powerRegistration := DllCall("User32\RegisterPowerSettingNotification", "ptr", A_ScriptHwnd,
    "ptr", powerGuid, "uint", 0, "ptr")
if !powerRegistration
    throw Error("Cannot subscribe to Windows display state changes.")
OnMessage(0x2B1, SessionChanged)
sessionRegistration := !!DllCall("Wtsapi32\WTSRegisterSessionNotification",
    "ptr", A_ScriptHwnd, "uint", 0)
if !sessionRegistration
    throw Error("Cannot subscribe to Windows session notifications; utility not started.")

if mode = "--check" {
    TurnOff()
    ExitApp(1)
}
if mode = "--test-rgb" {
    try {
        lighting.Darken()
        FileAppend("RGB off for 12 seconds; display unchanged.`n", "*")
        Sleep(12000)
    } finally {
        lighting.Restore()
    }
    FileAppend("Backend release requested; check worker logs for completion. Physical result needs observation.`n", "*")
    ExitApp(0)
}

SetupTray()
Persistent()
residentReady := true
SetTimer(() => RecoverPendingAura("startup"), -8000)
Log("Ready v" VERSION ". Windows standby; off=" offHotkey "; wake=" wakeKey ".")
if mode = "--settings"
    ShowSettings()
if mode = "--test-cycle" {
    ; A bounded commissioning check only; normal use has no automatic wake timer.
    TurnOff()
}

FinishTest() {
    Restore()
    FileAppend("PASS timed cycle completed; physical off/input behavior needs observation.`n", "*")
    ExitApp(0)
}

IgnoreInput(*) {
    return
}

; Send standard Windows standby/on with a bounded wait. Returns false instead of throwing: while
; monitors flap the shell can stall, and 26 Oct 01:04 a thrown timeout killed the whole utility and
; left the screens on. Our own window is tried first (DefWindowProc handles SC_MONITORPOWER, no
; dependence on explorer), then the shell window.
SetDisplayPower(state) {
    for target in [A_ScriptHwnd, DllCall("User32\GetShellWindow", "ptr")] {
        if !target
            continue
        result := 0
        if DllCall("User32\SendMessageTimeoutW", "ptr", target, "uint", 0x112,
            "uptr", 0xF170, "ptr", state, "uint", 2, "uint", 1500, "uptr*", &result, "ptr")
            return true
    }
    return false
}

TurnOff(*) {
    global active, busy, sawOff, unexpectedWakes, preparationCancellation, screensBefore, lightingBusy, standbyRequested, layoutSnapshot, layoutScreens
    if active || busy || wakeGate.pending
        return
    busy := true
    preparationCancellation := ""
    ; 1.23: switching off takes over from a wake that is still finishing: its cover and restore timers stop
    ; here, and the lighting step below stops any restore that is still running instead of waiting for it.
    SetTimer(FinishWakeDisplay, 0)
    SetTimer(WatchLightingRestore, 0)
    lighting.deferUiOnCancel := false
    if mode != "--check" {
        UpdateTray("Turning off")
        ShowNotice("Turning off screen and lights...", "Screens go dark now; lights and apps are handled next, out of sight."
            . "`n" wakeKey " wakes everything: lights first, then the screens. Esc cancels."
            . "`nYour apps keep running.", noticeDurationMs)
    }
    Log("Off requested" (mode = "--check" ? " (read-only activation check)." : "."))
    try {
        WaitForReleasedInputs(offHotkey, wakeKey)
        CheckPreparationCancellation(IsPreparationCancelled)
        if !DllCall("Kernel32\SetThreadExecutionState", "uint", 0x80000001, "uint")
            throw Error("Cannot keep Windows awake; cancelling.")
        if mode = "--check" {
            FileAppend("PASS release check, hotkeys, power/session subscriptions and keep-awake request; backend availability not checked; no lighting/display writes or DDC.`n", "*")
            ExitApp(0)
        }
        ; 1) Screens look off at once: black covers and input block. The display stays powered
        ;    while the lighting apps work, because Armoury Crate builds no UI during standby
        ;    (23 Oct: "control unavailable" and a display wake when it ran after standby).
        Critical("On")
        screensBefore := AttachedScreens()
        layoutSnapshot := WindowLayout.Capture()
        layoutScreens := screensBefore.Clone()
        active := true
        sawOff := false
        unexpectedWakes := 0
        keyboard.Start()
        BlockInput("MouseMove")
        ShowCurtains()
        RaiseNotice()
        UpdateTray("Off")
        Critical("Off")
        ; 2) Lighting systems and their apps, hidden behind the covers. A recovery run still using Armoury
        ;    Crate is stopped first (they would fight over its window; 1.23: off never waits for it).
        if recoveryPid && ProcessExist(recoveryPid) {
            EndProcessTree(recoveryPid)
            Log("Stopped the ASUS lights recovery run to switch off at once.")
        }
        lightingBusy := true
        try {
            WaitForLightingBeforeStandby(ObjBindMethod(lighting,"Darken"),
                ObjBindMethod(lighting,"CheckHealth"), IsPreparationCancelled)
        } catch PreparationCancelled {
            Log("Lighting preparation stopped by Esc or wake.")
            return ; that path restores lighting, then lifts the covers
        } catch Error as lightingError {
            ; The screens still go off; the skipped systems are reported after wake.
            Log("No lighting system could be controlled: " lightingError.Message)
        } finally {
            lightingBusy := false
        }
        if !active
            return
        ; 3) Then real display standby.
        standbyRequested := true
        if !SetDisplayPower(2) {
            Log("Display standby request timed out; retrying shortly.")
            SetTimer(ReapplyOff, -2000)
        }
        Log("Windows display-off requested for " MonitorGetCount() " display(s): " DescribeScreens(screensBefore)
            . "; " layoutSnapshot.Length " window positions saved.")
        SetTimer(CheckLighting, 5000)
        if wakeEarly
            RequestWake()
        if mode = "--test-cycle"
            SetTimer(FinishTest, -12000)
    } catch Error as err {
        try Restore()
        try HideCurtains() ; Restore() keeps the covers until lighting is released.
        try lighting.Restore()
        DllCall("Kernel32\SetThreadExecutionState", "uint", 0x80000000, "uint")
        Log("Off cancelled: " err.Message)
        if mode != "" {
            FileAppend("FAIL activation: " err.Message "`n", "**")
            ExitApp(1)
        }
        ShowNotice(err is PreparationCancelled ? "Screen-off cancelled" : "Screen-off could not start",
            err is PreparationCancelled ? preparationCancellation " Lighting restoration requested." : err.Message)
        UpdateTray(err is PreparationCancelled ? "Ready" : "Ready - last attempt failed")
    } finally {
        Critical("Off")
        busy := false
    }
}

; Cancelled by a lock during preparation, or by a wake request once the screens are off.
IsPreparationCancelled() => PreparationShouldStop(preparationCancellation, lightingBusy, active)

; Esc is the only user cancel. Before the screens are off it just stops preparation; once they
; are off it restores lights, then screens, without locking. restoreScreens := false is for an
; external Windows lock, which never counts as the user's cancel.
CancelPreparation(reason := "Cancelled with Esc.", restoreScreens := true) {
    global preparationCancellation
    if !busy
        return
    preparationCancellation := reason
    lighting.Restore()
    if active && restoreScreens {
        Log("Esc pressed: restoring lights, then screens.")
        Restore()
    }
}

; Hooks suppress ordinary input. An app/driver wake is switched off again until
; the wake key is used. External wakes can briefly flash; this is not a hardware lock.
DisplayPowerChanged(wParam, lParam, *) {
    global displayState, sawOff, unexpectedWakes
    if wParam != 0x8013 || !lParam
        return
    if DllCall("msvcrt\memcmp", "ptr", lParam, "ptr", powerGuid, "uptr", 16, "int")
        || NumGet(lParam, 16, "uint") < 4
        return
    displayState := NumGet(lParam, 20, "uint")
    ; Wake diagnostics: idle(any) counts injected input too, idle(physical) only real devices.
    ; A small any-idle with a large physical-idle means software woke the display.
    Log("Windows display state=" displayState "." (displayState != 0 ? " Idle: any input " A_TimeIdle " ms ago, physical " A_TimeIdlePhysical " ms ago." : ""))
    wakeGate.ObserveDisplay(displayState)
    if active && standbyRequested {
        if displayState = 0
            sawOff := true
        else {
            if sawOff
                unexpectedWakes += 1
            SetTimer(ReapplyOff, -1)
        }
    }
    return 1
}

CheckLighting() {
    if !active
        return
    problem := lighting.CheckHealth()
    if problem != "" {
        Log("RGB health: " problem "; display remains off until wake key.")
        UpdateTray("Off - RGB error")
        SetTimer(CheckLighting, 0)
    }
}

ReapplyOff() {
    if !(active && standbyRequested)
        return
    if !SetDisplayPower(2) {
        Log("Re-applying display standby timed out; retrying in 2 s.")
        SetTimer(ReapplyOff, -2000)
    }
}

WakeOnRelease(hook, vk, sc) {
    if active && vk = wakeVk
        RequestWake()
}

RequestWake() {
    global wakeEarly, preparationCancellation
    if !active || wakeGate.pending
        return
    if lightingBusy {
        ; 1.23 (owner, 7 Dec): a wake during switch-off wins at once. Until 1.22 the switch-off was finished
        ; first (about 20 s through agent-desktop) and the wake queued behind it. Now the lighting step stops
        ; now; the lights come back through the normal wake, held for sign-in when Windows will lock.
        if !wakeEarly {
            wakeEarly := true
            lighting.deferUiOnCancel := sessionLocked || wakeGate.enabled
            preparationCancellation := "Wake pressed while the lights were switching off."
            Log("Wake requested while lighting was being turned off; stopping that step now.")
        }
        SetTimer(RequestWake, -100)
        return
    }
    wakeEarly := false
    Log("Wake requested; lock-on-wake=" wakeGate.enabled ".")
    wakeGate.Request(A_TickCount)
    if wakeGate.pending {
        UpdateTray("Recovering")
        SetTimer(PollWake, 100)
    }
}

LockCurrentSession() {
    return !!DllCall("User32\LockWorkStation", "int")
}

; Locking waits for the covers to lift (display confirmed on), not for the lighting apps.
PollWake() {
    wakeGate.Poll(A_TickCount, coversLifted ? "restored" : "pending")
}

; A failed Armoury Crate restore leaves the ASUS lights on Dark and a marker file. Put them back as
; soon as the desktop is unlocked and nothing else is using Armoury Crate.
RecoverPendingAura(reason) {
    global recoveryPid
    marker := A_ScriptDir "\logs\aura-restore-pending.txt"
    if !FileExist(marker) || active || busy || sessionLocked || wakeGate.pending
        return
    if !(lighting.cfg.aura && lighting.cfg.auraMethod = "profile")
        return
    if lighting.workerPid || (recoveryPid && ProcessExist(recoveryPid))
        return
    prefix := A_ScriptDir "\logs\aura-recover-" A_TickCount
    command := '"' A_WinDir '\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Mta -ExecutionPolicy Bypass -File "'
        . A_ScriptDir '\AuraProfileWorker.ps1" -ParentId ' ProcessExist() ' -StatePrefix "' prefix '" -WakeEffect ' lighting.cfg.auraWake ' -RestoreOnly'
    pid := 0
    try Run(command, A_ScriptDir, "Hide", &pid)
    catch Error as err {
        Log("Could not start the ASUS lights recovery: " err.Message)
        return
    }
    recoveryPid := pid
    Log("ASUS lights were left on Dark by an earlier failed restore; restoring them now (" reason ").")
}

; Runs the lighting restore that waited for an unlocked desktop. Needs the lock screen gone.
RestoreLightingAfterUnlock() {
    if sessionLocked
        return
    if !lighting.HasDeferred() {
        RecoverPendingAura("after sign-in")
        return
    }
    count := lighting.RestoreDeferred()
    Log("Session unlocked: " count " deferred lighting restore(s) started.")
    SetTimer(WatchLightingRestore, 500)
}

WakeComplete() {
    global layoutValidUntil
    ; If Windows did not end up locked (lock failed or was skipped), do not keep Armoury waiting.
    if !sessionLocked
        SetTimer(RestoreLightingAfterUnlock, -500)
    SetTimer(PollWake,0)
    layoutValidUntil := A_TickCount + 15*60000
    UpdateTray()
    ; Monitors re-enumerate a few seconds after the signal returns.
    if screensBefore.Count
        SetTimer(CheckScreensReturned, -8000)
    ; A lighting system that could not be controlled stayed lit; say so once awake.
    if lighting.skipped.Length
        SetTimer(() => ShowNotice("Some lights were not turned off", lighting.SkippedText()
            . "`nSee Settings > Lighting and the RGB logs.", 20000), -1500)
    if exitAfterWake
        SetTimer((*) => ExitApp(),-10)
}

; Puts windows back where they were before standby (only within 15 minutes of the wake).
RestoreLayout(reason) {
    if !layoutSnapshot.Length || A_TickCount >= layoutValidUntil
        return
    if MissingScreens(layoutScreens, AttachedScreens()).Length
        return
    moved := WindowLayout.Restore(layoutSnapshot)
    Log("Window layout (" reason "): " moved " of " layoutSnapshot.Length " windows moved back.")
}

; Windows reports display-on even when a monitor stays dark or disappears.
CheckScreensReturned() {
    global screensBefore
    now := AttachedScreens()
    missing := MissingScreens(screensBefore, now)
    screensBefore := Map()
    if !missing.Length {
        Log("Screens back after wake: " DescribeScreens(now) ".")
        RestoreLayout("screens back")
        SetTimer(() => RestoreLayout("settled"), -5000)
        return
    }
    list := ""
    for label in missing
        list .= (list = "" ? "" : ", ") label
    Log("Screens missing after wake: " list "; present: " DescribeScreens(now) ".")
    UpdateTray("Ready - " list " missing")
    ShowNotice(list " did not come back", RecoveryAdvice(missing), 30000)
}

LockFailed(message) {
    Log("Wake recovery: " message)
    UpdateTray("Check wake log")
    ShowNotice("Screen Off recovery",message)
}

SessionChanged(event, sessionId, *) {
    global sessionLocked
    if event = 7 {
        sessionLocked := true
        Log("Windows confirmed session locked.")
        CancelPreparation("Windows locked during preparation.", false)
        if active {
            Restore(false) ; External lock: release input without forcing wake.
        }
        wakeGate.Confirm()
    } else if event = 8 {
        sessionLocked := false
        Log("Windows confirmed session unlocked.")
        SetTimer(RestoreLightingAfterUnlock, -1500)
        ; Windows can rearrange windows again when the desktop returns after sign-in.
        if layoutSnapshot.Length && A_TickCount < layoutValidUntil
            SetTimer(() => RestoreLayout("after sign-in"), -2000)
        UpdateTray()
    }
}

EmergencyKey(hook, vk, sc) {
    if vk != 0x1B
        return
    if GetKeyState("Ctrl", "P") && GetKeyState("Alt", "P")
        EmergencyExit()
    else if busy
        CancelPreparation()
}

EmergencyExit(*) {
    global exitAfterWake
    if active && wakeGate.enabled {
        exitAfterWake := true
        RequestWake()
        return
    }
    Restore(true, true)
    ExitApp()
}

; Wake order: release input, restore lighting and apps while the screens are still dark
; (covers up, display in standby), and only then bring the screens back.
Restore(restoreDisplay := true, synchronous := false, *) {
    global active, wakeFinishStarted, standbyRequested, coversLifted
    standbyRequested := false
    HideNotice() ; Never show a stale "turning off" message after wake/cancel.
    if !active {
        if IsObject(lighting)
            lighting.Restore()
        return
    }
    Critical("On")
    active := false
    SetTimer(ReapplyOff, 0)
    SetTimer(CheckLighting, 0)
    try {
        keyboard.Stop()
        BlockInput("MouseMoveOff")
        ; Armoury Crate cannot be driven on a locked desktop: hold its restore until sign-in when the
        ; session is locked or Windows is about to be locked after this wake.
        lighting.Restore(!synchronous && (sessionLocked || !restoreDisplay || wakeGate.enabled))
        if !restoreDisplay
            HideCurtains() ; external lock: the lock screen is already showing
    } finally {
        try keyboard.Stop()
        try BlockInput("MouseMoveOff")
        Critical("Off")
    }
    if !restoreDisplay {
        DllCall("Kernel32\SetThreadExecutionState", "uint", 0x80000000, "uint")
        UpdateTray()
        Log("Off mode ended; display left to Windows (external lock); input restored; lighting release requested"
            . (lighting.HasDeferred() ? "; Armoury Crate restore waits for sign-in." : "."))
        return
    }
    ; Power the display behind the black covers so Armoury Crate can restore its effect;
    ; the covers lift only after every lighting system has released.
    try SetDisplayPower(-1)
    DllCall("Kernel32\SetThreadExecutionState", "uint", 0x2, "uint")
    Log("Wake: input restored; display on behind covers; lighting release requested (runs in the background)"
        . (lighting.HasDeferred() ? "; Armoury Crate restore waits for sign-in." : "."))
    coversLifted := false
    wakeFinishStarted := A_TickCount
    if synchronous {
        lighting.RestoreDeferred()
        while !FinishWakeDisplay(true)
            Sleep(100)
    } else
        SetTimer(FinishWakeDisplay, 100)
}

; Returns true when finished. The lighting restore runs in the background: the covers lift as soon
; as no lighting app window can appear (Armoury Crate is parked off-screen), normally within a
; second; only emergency exit/shutdown (synchronous) waits for the restore to complete.
FinishWakeDisplay(synchronous := false) {
    global coversLifted
    status := IsObject(lighting) ? lighting.RestoreStatus() : "restored"
    ready := synchronous ? status != "pending" : (IsObject(lighting) ? lighting.AllHidden() : true)
    if !ready && A_TickCount-wakeFinishStarted < 65000
        return false
    SetTimer(FinishWakeDisplay, 0)
    Critical("On")
    coversLifted := true
    try HideCurtains()
    try SetDisplayPower(-1)
    DllCall("Kernel32\SetThreadExecutionState", "uint", 0x2, "uint")
    DllCall("Kernel32\SetThreadExecutionState", "uint", 0x80000000, "uint")
    Critical("Off")
    UpdateTray()
    Log("Covers lifted after " (A_TickCount-wakeFinishStarted) " ms; lighting " (status = "pending" ? "still restoring in the background" : status = "restored" ? "restored" : "finished with " status) ".")
    if status = "pending" && !synchronous
        SetTimer(WatchLightingRestore, 500)
    return true
}

; Reports a lighting problem that only shows up after the screens are already back.
WatchLightingRestore() {
    status := lighting.RestoreStatus()
    if status = "pending"
        return
    SetTimer(WatchLightingRestore, 0)
    Log("Background lighting restore finished: " status)
    if SubStr(status, 1, 6) = "ERROR|" {
        UpdateTray("Check lights")
        ShowNotice("Lights were not fully restored", SubStr(status, 7), 20000)
    }
}

ApplyConfiguration(cfg) {
    global offHotkey,wakeKey,wakeVk,lighting,noticeDurationMs
    ScreenOffConfig.Validate(cfg)
    if active || busy || wakeGate.pending || (lighting.workerPid && ProcessExist(lighting.workerPid))
        throw Error("Wait until screen-off recovery and lighting restoration finish before changing settings.")
    Hotkey(cfg.off,TurnOff)
    if cfg.off!=offHotkey
        Hotkey(offHotkey,"Off")
    offHotkey := cfg.off, wakeKey := cfg.wake, wakeVk := GetKeyVK(cfg.wake)
    noticeDurationMs := cfg.noticeMs
    lighting := LightingSet(cfg)
    wakeGate.enabled := cfg.lock
    UpdateTray()
}

ReloadConfiguration(command,*) {
    if active || busy || wakeGate.pending || (lighting.workerPid && ProcessExist(lighting.workerPid))
        return 2
    if command=0
        return 1
    try {
        ApplyConfiguration(ScreenOffConfig.Load(settings))
        Log("Configuration reloaded from command line; " lighting.Describe())
        return 1
    } catch Error as err {
        Log("Configuration rejected: " err.Message)
        return 3
    }
}

Cleanup(*) {
    try Restore(true, true)
    DllCall("Kernel32\SetThreadExecutionState", "uint", 0x80000000, "uint")
    if powerRegistration
        DllCall("User32\UnregisterPowerSettingNotification", "ptr", powerRegistration)
    if sessionRegistration
        DllCall("Wtsapi32\WTSUnRegisterSessionNotification", "ptr", A_ScriptHwnd)
}

; Startup failures end the utility. Once it is resident, an unexpected error is logged and the
; utility keeps running in its current state: ending it mid-blackout turned the screens on and
; left Armoury Crate open (26 Oct 01:04). Esc/the wake key and Ctrl+Alt+Esc still work.
HandleError(err, *) {
    Log("Error: " err.Message " (" err.What " line " err.Line ")")
    if mode != "" || !residentReady {
        try Restore(true, true)
        if mode != ""
            FileAppend(err.Message "`n", "**")
        else
            TrayTip(err.Message, "Screen Off stopped")
        ExitApp(1)
    }
    return 1
}

Log(message) {
    try FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") " " message "`n",
        A_ScriptDir "\screen-off.log", "UTF-8")
}
