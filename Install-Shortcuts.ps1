# Adds (or with -Remove, deletes) per-user shortcuts in the Start menu (folder "Screen Off") and on the Desktop:
#   Screen Off            starts Screen Off if it is not running and opens its Settings
#   Desktop Flows Studio  opens the desktop-flows studio (only when [Aura] FlowsCli in settings.ini points to it)
# No admin rights. The Startup shortcut stays with Install-Startup.ps1.
param([switch]$Remove, [switch]$NoDesktop)
$ErrorActionPreference = 'Stop'
$startDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'Screen Off'
$desktopDir = [Environment]::GetFolderPath('Desktop')
$names = @('Screen Off.lnk', 'Desktop Flows Studio.lnk')

if ($Remove) {
    foreach ($dir in @($startDir, $desktopDir)) {
        foreach ($name in $names) {
            $p = Join-Path $dir $name
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p; "Removed $p" }
        }
    }
    if ((Test-Path -LiteralPath $startDir) -and -not (Get-ChildItem -LiteralPath $startDir)) { Remove-Item -LiteralPath $startDir }
    return
}

$powershell = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$shell = New-Object -ComObject WScript.Shell
function New-Link([string]$Path, [string]$Arguments, [string]$WorkingDirectory, [string]$Icon, [string]$Description) {
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $powershell
    $link.Arguments = $Arguments
    $link.WorkingDirectory = $WorkingDirectory
    $link.WindowStyle = 7
    if ($Icon -and (Test-Path -LiteralPath $Icon)) { $link.IconLocation = $Icon + ',0' }
    $link.Description = $Description
    $link.Save()
    "Created $Path"
}

$targets = @($startDir)
if (-not $NoDesktop) { $targets += $desktopDir }
New-Item -ItemType Directory -Force -Path $startDir | Out-Null

$icon = Join-Path $PSScriptRoot 'assets\screen-off.ico'
$screenOffArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $PSScriptRoot 'Start-ScreenOff.ps1') + '" -Settings'
foreach ($dir in $targets) {
    New-Link (Join-Path $dir 'Screen Off.lnk') $screenOffArgs $PSScriptRoot $icon 'Screen Off: start it and open Settings (screens off: Ctrl+Alt+F12)'
}

# Desktop Flows studio: found through [Aura] FlowsCli = <fork>\desktop-flows\bin\desktop-flow.js
$ini = Join-Path $PSScriptRoot 'settings.ini'
$flowsCli = ''
if (Test-Path -LiteralPath $ini) {
    $m = [regex]::Match((Get-Content -LiteralPath $ini -Raw), '(?m)^FlowsCli=(.+)$')
    if ($m.Success) { $flowsCli = $m.Groups[1].Value.Trim() }
}
$studio = if ($flowsCli) { Join-Path (Split-Path (Split-Path $flowsCli -Parent) -Parent) 'Open-Studio.ps1' } else { '' }
if ($studio -and (Test-Path -LiteralPath $studio)) {
    $studioArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $studio + '"'
    foreach ($dir in $targets) {
        New-Link (Join-Path $dir 'Desktop Flows Studio.lnk') $studioArgs (Split-Path $studio -Parent) $icon 'Desktop Flows: see and run desktop flows, choose the engine Screen Off uses'
    }
} else {
    'Desktop Flows Studio shortcut skipped: set [Aura] FlowsCli in settings.ini to desktop-flows\bin\desktop-flow.js.'
}
