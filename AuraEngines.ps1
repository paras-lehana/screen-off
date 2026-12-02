# Reads which engine presses Armoury Crate's controls (Screen Off 1.22).
#   [Aura]
#   Engines=uia                      built-in UI Automation only (default)
#   Engines=agent-desktop,uia        agent-desktop first, built-in as fallback (needs FlowsCli + Node.js)
#   FlowsCli=C:\...\desktop-flows\bin\desktop-flow.js
# Read on every worker start, so a change (for example from the Desktop Flows studio) applies to the
# next lighting change without restarting Screen Off. An invalid Engines value falls back to uia.
$AURA_ENGINE_NAMES = @('uia', 'agent-desktop')

function Get-AuraEngineSettings([string]$SettingsPath) {
    $result = @{ Engines = @('uia'); FlowsCli = '' }
    if (-not $SettingsPath -or -not (Test-Path -LiteralPath $SettingsPath)) { return $result }
    $inside = $false
    foreach ($line in Get-Content -LiteralPath $SettingsPath) {
        if ($line -match '^\s*\[([^\]]+)\]\s*$') { $inside = ($Matches[1] -eq 'Aura'); continue }
        if (-not $inside) { continue }
        if ($line -match '^\s*Engines\s*=(.*)$') {
            $list = @($Matches[1].Split(',') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
            $known = @($list | Where-Object { $AURA_ENGINE_NAMES -contains $_ })
            if ($list.Count -gt 0 -and $known.Count -eq $list.Count) { $result.Engines = @($known | Select-Object -Unique) }
        } elseif ($line -match '^\s*FlowsCli\s*=(.*)$') {
            $result.FlowsCli = $Matches[1].Trim()
        }
    }
    return $result
}

# The flow runs only when agent-desktop is in the list and the desktop-flows CLI exists.
function Test-UseFlows($EngineSettings) {
    return ($EngineSettings.Engines -contains 'agent-desktop') -and $EngineSettings.FlowsCli -and (Test-Path -LiteralPath $EngineSettings.FlowsCli)
}
