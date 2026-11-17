#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Registers (or removes) the DesktopSwitcher scheduled tasks.

.DESCRIPTION
    \DesktopSwitcher\Download  - SYSTEM, every -IntervalHours: Unsplash download + PersonalizationCSP (HKLM)
    \DesktopSwitcher\Apply     - -UserId, at logon and on demand: immediate desktop/lock screen refresh

.PARAMETER UserId
    The user whose session gets the immediate refresh. Defaults to the user running this script;
    pass it explicitly if you elevate with a separate admin account.

.PARAMETER RunNow
    Start the Download task right after registering.

.PARAMETER Uninstall
    Remove both tasks (leaves registry values and downloaded wallpapers in place).
#>
[CmdletBinding()]
param(
    [string]$UserId = [Security.Principal.WindowsIdentity]::GetCurrent().Name,
    [ValidateRange(1, 168)][int]$IntervalHours = 1,
    [switch]$RunNow,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

if ($Uninstall) {
    foreach ($name in $DownloadTaskName, $ApplyTaskName) {
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "Removed $TaskPath$name"
    }
    return
}

# Windows PowerShell 5.1 on purpose: no dependency on PS 7, and the lock screen WinRT API needs it
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$conhost    = Join-Path $env:SystemRoot 'System32\conhost.exe'

function New-ScriptArguments([string]$Script) {
    # 5.1's machine policy is Undefined (= Restricted) on this machine; RemoteSigned for this process
    # only lets the local repo scripts run while still blocking downloaded ones
    "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$(Join-Path $PSScriptRoot $Script)`""
}

# --- Download task (SYSTEM) -------------------------------------------------------------------
$downloadAction    = New-ScheduledTaskAction -Execute $powershell -Argument (New-ScriptArguments 'Switch-Wallpaper.ps1') -WorkingDirectory $PSScriptRoot
$downloadTrigger   = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours $IntervalHours)
$downloadPrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$downloadSettings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

Register-ScheduledTask -TaskPath $TaskPath -TaskName $DownloadTaskName -Force `
    -Description "Downloads an Unsplash wallpaper every $IntervalHours hours and sets it via PersonalizationCSP." `
    -Action $downloadAction -Trigger $downloadTrigger -Principal $downloadPrincipal -Settings $downloadSettings | Out-Null
Write-Host "Registered $TaskPath$DownloadTaskName (SYSTEM, every $IntervalHours h)"

# --- Apply task (interactive user) ------------------------------------------------------------
# conhost --headless avoids the console window flashing up in the user's session
$applyAction    = New-ScheduledTaskAction -Execute $conhost -Argument "--headless `"$powershell`" $(New-ScriptArguments 'Set-UserWallpaper.ps1')" -WorkingDirectory $PSScriptRoot
$applyTrigger   = New-ScheduledTaskTrigger -AtLogOn -User $UserId
$applyPrincipal = New-ScheduledTaskPrincipal -UserId $UserId -LogonType Interactive -RunLevel Limited
$applySettings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

Register-ScheduledTask -TaskPath $TaskPath -TaskName $ApplyTaskName -Force `
    -Description 'Applies the current DesktopSwitcher wallpaper to the desktop and lock screen of the logged-on user.' `
    -Action $applyAction -Trigger $applyTrigger -Principal $applyPrincipal -Settings $applySettings | Out-Null
Write-Host "Registered $TaskPath$ApplyTaskName ($UserId, at logon + after each download)"

# --- Show what is actually registered ---------------------------------------------------------
$(foreach ($name in $DownloadTaskName, $ApplyTaskName) {
    $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $name
    $info = $task | Get-ScheduledTaskInfo
    [pscustomobject]@{
        Task     = "$TaskPath$name"
        RunAs    = $task.Principal.UserId
        Script   = ([regex]::Match($task.Actions[0].Arguments, '-File "([^"]+)"')).Groups[1].Value
        Interval = ($task.Triggers | ForEach-Object { if ($_.Repetition.Interval) { $_.Repetition.Interval } else { $_.CimClass.CimClassName -replace '^MSFT_Task|Trigger$' } }) -join ', '
        NextRun  = $info.NextRunTime
    }
}) | Format-List

if ($RunNow) {
    Start-ScheduledTask -TaskPath $TaskPath -TaskName $DownloadTaskName
    Write-Host "Started $TaskPath$DownloadTaskName - see $LogFile"
}
