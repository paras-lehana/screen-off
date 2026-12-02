#Requires AutoHotkey v2.0
; One worker process per lighting system. A controller never silently falls back to a
; different system; LightingSet runs the systems the owner switched on, side by side.
class LightingController {
    ; kind: aura | corsair | openrgb | dynamic
    __New(kind, cfg) {
        this.kind := kind
        this.cfg := cfg
        this.label := Map("aura","ASUS Aura","corsair","Corsair iCUE","openrgb","OpenRGB","dynamic","Dynamic Lighting")[kind]
        this.workerPid := 0
        this.prefix := ""
    }
    Darken(isCancelled := 0) {
        if IsObject(isCancelled)
            CheckPreparationCancellation(isCancelled)
        this.WaitForPreviousWorker(isCancelled)
        if this.HasOwnProp("restoreRequested")
            this.DeleteProp("restoreRequested")
        DirCreate(A_ScriptDir "\logs")
        this.prefix := A_ScriptDir "\logs\rgb-" this.kind "-" ProcessExist() "-" A_TickCount
        shell := '"' A_WinDir '\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Mta -ExecutionPolicy Bypass -File "'
        common := ' -ParentId ' ProcessExist() ' -StatePrefix "' this.prefix '"'
        switch this.kind {
            case "aura":
                if this.cfg.auraMethod="profile"
                    command := shell A_ScriptDir '\AuraProfileWorker.ps1"' common
                        . ' -WakeEffect ' this.cfg.auraWake ' -RestorePrevious ' (this.cfg.auraPrevious ? 1 : 0)
                else
                    command := shell A_ScriptDir '\AuraWorker.ps1"' common ' -AuraEnabled 1 -CorsairEnabled 0'
            case "corsair":
                command := shell A_ScriptDir '\CorsairWorker.ps1"' common ' -Devices "' this.cfg.corsairDevices '"'
            default:
                helper := A_ScriptDir "\LightingHost\publish\ScreenOff.LightingHost.exe"
                if !FileExist(helper)
                    throw Error("Lighting helper is missing. Run Build-LightingHost.ps1 first.")
                command := '"' helper '" --backend ' this.kind ' --parent ' ProcessExist()
                    . ' --state "' this.prefix '" --port ' this.cfg.port
        }
        pid := 0
        Run(command, A_ScriptDir, "Hide", &pid)
        this.workerPid := pid
        ; 90 s (was 45 s): an agent-desktop flow (1.22) takes 10-20 s on top of a cold Armoury Crate start.
        deadline := A_TickCount+90000
        Loop {
            if IsObject(isCancelled) && isCancelled.Call() {
                this.Restore()
                CheckPreparationCancellation(isCancelled)
            }
            status := this.ReadStatus()
            if SubStr(status,1,8) = "APPLIED|" {
                Log(this.label " black submitted; physical result unverified: " SubStr(status,9))
                return
            }
            if SubStr(status,1,6) = "ERROR|" || !ProcessExist(pid) {
                this.Restore()
                throw Error(status != "" ? SubStr(status,7) : "worker exited")
            }
            if A_TickCount >= deadline {
                this.Restore()
                throw Error("preparation exceeded 90 seconds")
            }
            Sleep(50)
        }
    }
    ; Off pressed right after a wake (6 Nov 01:29:00, 3 s after): the restore was still running, both systems
    ; were skipped and the lights stayed on while the screens went off. Wait for it behind the covers instead.
    WaitForPreviousWorker(isCancelled := 0, limitMs := 120000) {
        if !this.workerPid || !ProcessExist(this.workerPid)
            return
        waited := A_TickCount
        while ProcessExist(this.workerPid) && A_TickCount-waited < limitMs {
            if IsObject(isCancelled) && isCancelled.Call()
                CheckPreparationCancellation(isCancelled)
            Sleep(100)
        }
        if ProcessExist(this.workerPid)
            throw Error("The previous " this.label " worker is still restoring. Try again shortly.")
        Log("Waited " Round((A_TickCount-waited)/1000, 1) " s for the previous " this.label " restore before switching off.")
    }
    ReadStatus() {
        status := ""
        try status := FileRead(this.prefix ".status", "UTF-8")
        return status
    }
    ; Armoury Crate's restore clicks its own UI, which Windows does not allow on a locked desktop
    ; (27 Oct: a lock at the moment of release left the ASUS lights on Dark).
    ; Corsair too: iCUE pauses its SDK and drops our control while locked (1 Nov: releasing during the
    ; lock left the K100 black), so its hand-back is done after sign-in.
    NeedsUnlockedSession() => (this.kind = "aura" && this.cfg.auraMethod = "profile") || this.kind = "corsair"

    ; True once the system has nothing that could appear on screen: no app window (non-UI
    ; systems), or the worker parked/closed it (<prefix>.hidden), or the worker is gone.
    Hidden() {
        if !this.workerPid || !ProcessExist(this.workerPid)
            return true
        if this.kind != "aura" || this.cfg.auraMethod != "profile"
            return true
        return FileExist(this.prefix ".hidden") != ""
    }
    Restore() {
        if this.prefix != "" && !FileExist(this.prefix ".stop") {
            try FileDelete(this.prefix ".hidden") ; the restore re-signals once the window is safe
            FileAppend("release", this.prefix ".stop", "UTF-8")
            this.restoreRequested := A_TickCount
        }
    }
    RestoreStatus() {
        if !this.workerPid
            return "restored"
        status := this.ReadStatus()
        ; Dynamic Lighting releases remaining WinRT ownership at process exit.
        if ProcessExist(this.workerPid) {
            ; A vendor call that never returns must not keep devices dark: ending the
            ; process makes the vendor service drop its control and restore lighting.
            if this.HasOwnProp("restoreRequested") && A_TickCount-this.restoreRequested > 120000 {
                ProcessClose(this.workerPid)
                return "ERROR|" this.label " worker did not release within 120 s and was ended; its service restores lighting."
            }
            return "pending"
        }
        if SubStr(status,1,9) = "RESTORED|"
            return "restored"
        return SubStr(status,1,6) = "ERROR|" ? status : "ERROR|" this.label " worker exited without restoration confirmation."
    }
    CheckHealth() {
        if !this.workerPid
            return ""
        status := this.ReadStatus()
        if SubStr(status,1,6) = "ERROR|" || !ProcessExist(this.workerPid)
            return this.label ": " (status != "" ? status : "worker stopped")
        return ""
    }
}

; The lighting systems switched on in settings. A system that cannot be controlled is
; skipped and reported after wake; screen-off is cancelled only when every system fails.
class LightingSet {
    __New(cfg) {
        this.cfg := cfg
        this.controllers := []
        for kind in ["aura","corsair","openrgb","dynamic"]
            if cfg.%kind%
                this.controllers.Push(LightingController(kind, cfg))
        this.active := []
        this.skipped := []
        this.skippedControllers := []
        this.deferred := []
    }
    Describe() => ScreenOffConfig.Describe(this.cfg)
    ; A running worker blocks reconfiguration until it has released its devices.
    workerPid {
        get {
            for controller in this.controllers
                if controller.workerPid && ProcessExist(controller.workerPid)
                    return controller.workerPid
            return 0
        }
    }
    Darken(isCancelled := 0) {
        this.active := [], this.skipped := [], this.skippedControllers := []
        for controller in this.controllers {
            try {
                controller.Darken(isCancelled)
                this.active.Push(controller)
            } catch PreparationCancelled as err {
                this.Restore()
                throw err
            } catch Error as err {
                this.skipped.Push(controller.label ": " err.Message)
                this.skippedControllers.Push(controller)
                Log("Lighting skipped - " controller.label ": " err.Message)
            }
        }
        if this.controllers.Length && !this.active.Length
            throw Error("No lighting system could be controlled. " this.SkippedText())
    }
    SkippedText() {
        text := ""
        for item in this.skipped
            text .= (text = "" ? "" : "`n") item
        return text
    }
    ; While the session is locked (or about to be), systems that need an unlocked desktop are held
    ; until RestoreDeferred(); the others restore at once.
    Restore(deferUi := false) {
        for controller in this.controllers {
            if deferUi && controller.NeedsUnlockedSession() && controller.workerPid && ProcessExist(controller.workerPid) {
                this.Defer(controller)
                continue
            }
            controller.Restore()
        }
    }
    Defer(controller) {
        for held in this.deferred
            if held = controller
                return
        this.deferred.Push(controller)
    }
    HasDeferred() => this.deferred.Length > 0
    RestoreDeferred() {
        held := this.deferred
        this.deferred := []
        for controller in held
            controller.Restore()
        return held.Length
    }
    AllHidden() {
        for controller in this.controllers
            if !controller.Hidden()
                return false
        return true
    }
    ; Every system that was started counts, including one interrupted before it finished
    ; turning lights off: the screens must not return while its app is still busy.
    RestoreStatus() {
        result := "restored"
        for controller in this.controllers {
            skipped := false
            for skippedOne in this.skippedControllers
                skipped := skipped || skippedOne = controller
            if skipped
                continue
            status := controller.RestoreStatus()
            if status = "pending"
                return "pending"
            if status != "restored"
                result := status
        }
        return result
    }
    CheckHealth() {
        for controller in this.active
            if problem := controller.CheckHealth()
                return problem
        return ""
    }
}
