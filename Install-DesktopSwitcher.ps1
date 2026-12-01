<#
.SYNOPSIS
    Registers (or removes) the DesktopSwitcher scheduled tasks.

.DESCRIPTION
    Machine mode (default, needs an elevated PowerShell):
      \DesktopSwitcher\Download  - SYSTEM, every -IntervalHours: photo download + PersonalizationCSP (HKLM)
      \DesktopSwitcher\Apply     - -UserId, at logon and on demand: immediate desktop/lock screen refresh

    User mode (-UserOnly, no admin rights needed):
      \DesktopSwitcher\Switch-<user> - the current user, every -IntervalHours: download + apply in one go.
      No PersonalizationCSP, so the sign-in screen before anyone logs on keeps its old image.

.PARAMETER UserId
    Machine mode: the user whose session gets the immediate refresh. Defaults to the user running this
    script; pass it explicitly if you elevate with a separate admin account.

.PARAMETER UserOnly
    Install for the current user only, without admin rights.

.PARAMETER RunNow
    Start the download right after registering.

.PARAMETER Uninstall
    Remove the tasks (leaves registry values and downloaded wallpapers in place). Without admin rights
    only your own user-mode task can be removed.
#>
[CmdletBinding()]
param(
    [string]$UserId = [Security.Principal.WindowsIdentity]::GetCurrent().Name,
    [ValidateRange(1, 168)][int]$IntervalHours = 1,
    [switch]$UserOnly,
    [switch]$RunNow,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Remove-DesktopSwitcherTask([string]$Name) {
    # Non-admins can't see the SYSTEM task at all, so "not found" and "not allowed" look the same
    if (-not (Get-ScheduledTask -TaskPath $TaskPath -TaskName $Name -ErrorAction SilentlyContinue)) { return }
    try {
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $Name -Confirm:$false
        Write-Host "Removed $TaskPath$Name"
    } catch {
        Write-Host "Could not remove $TaskPath$Name (needs admin rights?): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

if ($Uninstall) {
    Remove-DesktopSwitcherTask (Get-UserTaskName -UserId $UserId)
    if ($isElevated) {
        foreach ($name in $DownloadTaskName, $ApplyTaskName) { Remove-DesktopSwitcherTask $name }
    } else {
        # Not Apply either, although a user can see it: that would leave a machine-mode install half-working
        Write-Host 'Not elevated: only the user-mode task was removed. A machine-mode install can only be removed from an elevated PowerShell.'
    }
    return
}

if (-not $UserOnly -and -not $isElevated) {
    throw 'Machine mode needs an elevated PowerShell. Run it as administrator, or use -UserOnly to install without admin rights.'
}

# Windows PowerShell 5.1 on purpose: no dependency on PS 7, and the lock screen WinRT API needs it
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$conhost    = Join-Path $env:SystemRoot 'System32\conhost.exe'

function New-ScriptArguments([string]$Script, [string]$Extra) {
    # 5.1's machine policy is Undefined (= Restricted) on this machine; RemoteSigned for this process
    # only lets the local repo scripts run while still blocking downloaded ones
    "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File `"$(Join-Path $PSScriptRoot $Script)`" $Extra".TrimEnd()
}

# Shared by the Download task and the user-mode task
$downloadTrigger  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours $IntervalHours)
$downloadSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

if ($UserOnly) {
    # --- User mode: one task, as the current user ---------------------------------------------
    $UserId   = [Security.Principal.WindowsIdentity]::GetCurrent().Name   # a non-admin can only register for itself
    $userTask = Get-UserTaskName -UserId $UserId
    # A machine-mode install would fight this one: its CSP values win at every logon/policy refresh
    $csp = Get-ItemProperty -Path $CspKey -ErrorAction SilentlyContinue
    if ($csp.DesktopImagePath) {
        Write-Warning "PersonalizationCSP values are set (machine mode was installed before). They override user mode; remove them in an elevated PowerShell: Remove-Item '$CspKey'"
    }
    # conhost --headless avoids the console window flashing up every hour
    $action    = New-ScheduledTaskAction -Execute $conhost -Argument "--headless `"$powershell`" $(New-ScriptArguments 'Switch-Wallpaper.ps1' '-UserOnly')" -WorkingDirectory $PSScriptRoot
    $principal = New-ScheduledTaskPrincipal -UserId $UserId -LogonType Interactive -RunLevel Limited

    Register-ScheduledTask -TaskPath $TaskPath -TaskName $userTask -Force `
        -Description "Downloads a wallpaper every $IntervalHours hours and applies it to the desktop and lock screen of $UserId (user mode, no admin rights)." `
        -Action $action -Trigger $downloadTrigger -Principal $principal -Settings $downloadSettings | Out-Null
    Write-Host "Registered $TaskPath$userTask ($UserId, every $IntervalHours h)"
    $shownTasks = @($userTask)
    $startTask  = $userTask
} else {
    # --- Download task (SYSTEM) ---------------------------------------------------------------
    $downloadAction    = New-ScheduledTaskAction -Execute $powershell -Argument (New-ScriptArguments 'Switch-Wallpaper.ps1') -WorkingDirectory $PSScriptRoot
    $downloadPrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest

    Register-ScheduledTask -TaskPath $TaskPath -TaskName $DownloadTaskName -Force `
        -Description "Downloads a wallpaper every $IntervalHours hours and sets it via PersonalizationCSP." `
        -Action $downloadAction -Trigger $downloadTrigger -Principal $downloadPrincipal -Settings $downloadSettings | Out-Null
    Write-Host "Registered $TaskPath$DownloadTaskName (SYSTEM, every $IntervalHours h)"

    # --- Apply task (interactive user) --------------------------------------------------------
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

    # A user-mode task from an earlier install would download a second photo every hour
    Remove-DesktopSwitcherTask (Get-UserTaskName -UserId $UserId)
    $shownTasks = @($DownloadTaskName, $ApplyTaskName)
    $startTask  = $DownloadTaskName
}

# --- Show what is actually registered ---------------------------------------------------------
$(foreach ($name in $shownTasks) {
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
    Start-ScheduledTask -TaskPath $TaskPath -TaskName $startTask
    Write-Host "Started $TaskPath$startTask - see $LogFile"
}
