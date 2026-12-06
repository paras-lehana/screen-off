#Requires AutoHotkey v2.0
#Warn All, StdOut
#Include InputRelease.ahk
#Include StandbyPreparation.ahk
#Include Configuration.ahk
#Include Lighting.ahk
; LightingSet aggregation with fake controllers: no workers, LEDs, display or input.
Log(message) {
}
class FakeController {
    __New(label, darken := "ok", restore := "restored", health := "") {
        this.label := label, this.mode := darken, this.status := restore
        this.health := health, this.workerPid := 0, this.restored := false
    }
    Darken(isCancelled := 0) {
        if this.mode = "fail"
            throw Error("unreachable")
        if this.mode = "cancel"
            throw PreparationCancelled("cancelled")
    }
    Restore(*) => this.restored := true
    RestoreStatus() => this.status
    hiddenSignal := true
    Hidden() => this.hiddenSignal
    needsUnlock := false
    NeedsUnlockedSession() => this.needsUnlock
    CheckHealth() => this.health
}
Check(ok, label) {
    global checks
    if !ok
        throw Error(label)
    checks += 1
}
SetOf(controllers*) {
    set := LightingSet({aura:false,corsair:false,openrgb:false,dynamic:false,corsairDevices:"keyboard",
        port:6742,auraMethod:"profile",auraWake:"breathing",auraPrevious:false})
    for controller in controllers
        set.controllers.Push(controller)
    return set
}
checks := 0
try {
    lights := SetOf()
    lights.Darken()
    Check(!lights.active.Length && lights.RestoreStatus()="restored" && lights.workerPid=0, "Display-only set is a no-op")
    lights := SetOf(FakeController("Aura"), FakeController("Corsair"))
    lights.Darken()
    Check(lights.active.Length=2 && !lights.skipped.Length, "Both systems darkened")
    lights := SetOf(FakeController("Aura"), FakeController("Corsair","fail","ERROR|x"))
    lights.Darken()
    Check(lights.active.Length=1 && InStr(lights.SkippedText(),"Corsair: unreachable"), "One failure is skipped and reported")
    Check(lights.RestoreStatus()="restored", "A skipped system does not block wake recovery")
    failed := false
    try SetOf(FakeController("Aura","fail"), FakeController("Corsair","fail")).Darken()
    catch Error as caught
        failed := InStr(caught.Message, "No lighting system")
    Check(failed, "All systems failing cancels screen-off")
    aura := FakeController("Aura"), corsair := FakeController("Corsair","cancel")
    cancelled := false
    try SetOf(aura, corsair).Darken()
    catch PreparationCancelled
        cancelled := true
    Check(cancelled && aura.restored && corsair.restored, "Cancellation restores every system and propagates")
    lights := SetOf(FakeController("Aura","ok","pending"), FakeController("Corsair","ok","ERROR|release"))
    lights.Darken()
    Check(lights.RestoreStatus()="pending", "Any pending worker keeps recovery waiting")
    lights.active[1].status := "restored"
    Check(lights.RestoreStatus()="ERROR|release", "A release error is reported")
    lights := SetOf(FakeController("Aura","ok","restored","Aura: worker stopped"), FakeController("Corsair"))
    lights.Darken()
    Check(lights.CheckHealth()="Aura: worker stopped", "Health reports the first active problem")
    ; Wake pressed while the second system was still switching off: it must still be awaited.
    first := FakeController("Aura"), second := FakeController("Corsair","cancel","pending")
    lights := SetOf(first, second)
    try lights.Darken()
    catch PreparationCancelled
        checks += 0
    Check(lights.RestoreStatus()="pending", "Interrupted system keeps the screens from returning")
    second.status := "restored"
    Check(lights.RestoreStatus()="restored", "Screens may return once every started system is restored")
    ; A system that failed to start never blocks the wake.
    lights := SetOf(FakeController("Aura"), FakeController("Corsair","fail","pending"))
    lights.Darken()
    Check(lights.RestoreStatus()="restored", "A skipped system is not awaited")
    ; Screens may return while lighting still works, but only once nothing can show on screen.
    quiet := FakeController("Corsair"), windowed := FakeController("Aura","ok","pending")
    windowed.hiddenSignal := false
    lights := SetOf(quiet, windowed)
    lights.Darken()
    Check(!lights.AllHidden(), "A system with a visible app window keeps the covers up")
    windowed.hiddenSignal := true
    Check(lights.AllHidden() && lights.RestoreStatus()="pending", "Covers may lift while the restore is still running")
    Check(SetOf().AllHidden(), "Display-only set has nothing to hide")
    ; Armoury Crate cannot be driven on a locked desktop: its restore waits for sign-in, others do not.
    armoury := FakeController("Aura"), armoury.needsUnlock := true, armoury.workerPid := DllCall("GetCurrentProcessId")
    keyboard := FakeController("Corsair")
    lights := SetOf(armoury, keyboard)
    lights.Darken()
    lights.Restore(true)
    Check(keyboard.restored && !armoury.restored && lights.HasDeferred(), "Locked: only the UI-free system restores")
    Check(lights.RestoreDeferred() = 1 && armoury.restored && !lights.HasDeferred(), "Sign-in releases the deferred restore once")
    armoury2 := FakeController("Aura"), armoury2.needsUnlock := true, armoury2.workerPid := DllCall("GetCurrentProcessId")
    lights := SetOf(armoury2, FakeController("Corsair"))
    lights.Darken()
    lights.Restore(false)
    Check(armoury2.restored && !lights.HasDeferred(), "Unlocked session restores everything at once")
    ; Which real systems need an unlocked desktop: Armoury Crate's UI route and Corsair (iCUE pauses its SDK when locked).
    profileCfg := {auraMethod:"profile", port:6742}, sdkCfg := {auraMethod:"sdk", port:6742}
    Check(LightingController("aura", profileCfg).NeedsUnlockedSession(), "Aura profile (UI) waits for sign-in")
    Check(!LightingController("aura", sdkCfg).NeedsUnlockedSession(), "Aura SDK does not need the UI")
    Check(LightingController("corsair", sdkCfg).NeedsUnlockedSession(), "Corsair hand-back waits for sign-in")
    Check(!LightingController("openrgb", sdkCfg).NeedsUnlockedSession(), "OpenRGB restores immediately")
    ; Off pressed while the previous wake's lighting work is still running (owner, 7 Dec): take over at once.
    worker := LightingController("aura", profileCfg)
    Check(worker.TakeOverPreviousWorker() = "none", "No previous worker: nothing to take over")
    worker.prefix := A_Temp "\screenoff-test-" A_TickCount
    Run('"' A_WinDir '\System32\PING.EXE" -n 30 127.0.0.1', , "Hide", &longPid)
    worker.workerPid := longPid
    worker.restoreRequested := A_TickCount
    started := A_TickCount
    Check(worker.TakeOverPreviousWorker() = "stopped" && !ProcessExist(longPid) && A_TickCount-started < 5000,
        "A restore that is still running is stopped at once, not waited for")
    worker.DeleteProp("restoreRequested")
    Run('"' A_WinDir '\System32\PING.EXE" -n 30 127.0.0.1', , "Hide", &heldPid)
    worker.workerPid := heldPid
    FileAppend("APPLIED|test", worker.prefix ".status", "UTF-8")
    Check(worker.TakeOverPreviousWorker() = "kept" && ProcessExist(heldPid), "A worker still holding the lights dark is kept (quick re-off)")
    FileDelete(worker.prefix ".status")
    Check(worker.TakeOverPreviousWorker() = "stopped" && !ProcessExist(heldPid), "A worker that never reported dark is stopped")
    Run('"' A_WinDir '\System32\PING.EXE" -n 30 127.0.0.1', , "Hide", &releasedPid)
    worker.workerPid := releasedPid
    FileAppend("APPLIED|test", worker.prefix ".status", "UTF-8")
    FileAppend("release", worker.prefix ".stop", "UTF-8")
    Check(worker.TakeOverPreviousWorker() = "stopped" && !ProcessExist(releasedPid), "A worker already told to restore is stopped")
    try FileDelete(worker.prefix ".*")
    ; Switching off again drops a restore that was held for sign-in.
    heldAura := FakeController("Aura"), heldAura.needsUnlock := true, heldAura.workerPid := DllCall("GetCurrentProcessId")
    lights := SetOf(heldAura, FakeController("Corsair"))
    lights.Darken()
    lights.Restore(true)
    Check(lights.HasDeferred(), "A restore is held for sign-in before the re-off")
    lights.Darken()
    Check(!lights.HasDeferred(), "Switching off again clears the held restore")
    ; Wake pressed during switch-off while Windows will lock: UI systems wait for sign-in, others restore now.
    ui := FakeController("Aura","cancel"), ui.needsUnlock := true, ui.workerPid := DllCall("GetCurrentProcessId")
    plain := FakeController("OpenRGB")
    lights := SetOf(plain, ui)
    lights.deferUiOnCancel := true
    try lights.Darken()
    catch PreparationCancelled
        checks += 0
    Check(plain.restored && !ui.restored && lights.HasDeferred(), "Wake during switch-off: the UI restore is held for sign-in")
    FileAppend("PASS " checks " lighting-set checks; fake controllers and short ping processes only.`n", "*")
} catch Error as testError {
    FileAppend("FAIL " testError.Message "`n", "**")
    ExitApp(1)
}
