# Offline checks for AuraEngines.ps1 (which engine presses Armoury Crate's controls). No hardware.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AuraEngines.ps1')
$dir = Join-Path ([IO.Path]::GetTempPath()) ('screenoff-engines-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir | Out-Null
$checks = 0
function Check([bool]$ok, [string]$label) { if (-not $ok) { throw ('FAIL ' + $label) }; $script:checks++ }
function Settings([string]$text) { $p = Join-Path $dir 'settings.ini'; [IO.File]::WriteAllText($p, $text); return $p }
try {
    $s = Get-AuraEngineSettings (Join-Path $dir 'missing.ini')
    Check (($s.Engines -join ',') -eq 'uia' -and $s.FlowsCli -eq '') 'missing file means built-in only'
    $s = Get-AuraEngineSettings (Settings "[Aura]`r`nMethod=profile`r`n")
    Check (($s.Engines -join ',') -eq 'uia') 'no Engines key means built-in only'
    $s = Get-AuraEngineSettings (Settings "[Aura]`r`nEngines= Agent-Desktop , uia `r`nFlowsCli= C:\x\desktop-flow.js `r`n[Lighting]`r`nEngines=uia`r`n")
    Check (($s.Engines -join ',') -eq 'agent-desktop,uia') 'order, case and spaces'
    Check ($s.FlowsCli -eq 'C:\x\desktop-flow.js') 'FlowsCli trimmed'
    $s = Get-AuraEngineSettings (Settings "[Aura]`nEngines=robot,uia`n")
    Check (($s.Engines -join ',') -eq 'uia') 'an unknown engine falls back to built-in only'
    $s = Get-AuraEngineSettings (Settings "[Aura]`nEngines=agent-desktop,agent-desktop`n")
    Check (($s.Engines -join ',') -eq 'agent-desktop') 'duplicates collapse'
    $s = Get-AuraEngineSettings (Settings "[Other]`nEngines=agent-desktop`n")
    Check (($s.Engines -join ',') -eq 'uia') 'only the [Aura] section counts'
    $cli = Join-Path $dir 'desktop-flow.js'
    Check (-not (Test-UseFlows @{ Engines = @('agent-desktop', 'uia'); FlowsCli = $cli })) 'no flows when the CLI file is missing'
    [IO.File]::WriteAllText($cli, '//')
    Check (Test-UseFlows @{ Engines = @('agent-desktop', 'uia'); FlowsCli = $cli }) 'flows when agent-desktop is listed and the CLI exists'
    Check (-not (Test-UseFlows @{ Engines = @('uia'); FlowsCli = $cli })) 'no flows when only uia is listed'
    Write-Output ('PASS ' + $checks + ' aura-engine settings checks; temp files only.')
} finally {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
