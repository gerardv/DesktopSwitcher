<#
.SYNOPSIS
    Applies the wallpaper from the PersonalizationCSP registry values to the current user's
    desktop and lock screen immediately.

.DESCRIPTION
    Runs as the logged-on user from the scheduled task \DesktopSwitcher\Apply (at logon, and
    started by the Download task after each switch). Must run in Windows PowerShell 5.1:
    PowerShell 7 cannot load the WinRT LockScreen API.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

function Set-DesktopWallpaper {
    param([Parameter(Mandatory)][string]$ImagePath)

    if (-not ('DesktopSwitcher.NativeMethods' -as [type])) {
        Add-Type -Namespace DesktopSwitcher -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool SystemParametersInfo(int uiAction, int uiParam, string pvParam, int fWinIni);
'@
    }
    # Style: 10 = Fill (crop to screen, keep aspect ratio)
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper  -Value '0'

    $SPI_SETDESKWALLPAPER = 0x0014
    $SPIF_UPDATEINIFILE_SENDCHANGE = 0x01 -bor 0x02
    if (-not [DesktopSwitcher.NativeMethods]::SystemParametersInfo($SPI_SETDESKWALLPAPER, 0, $ImagePath, $SPIF_UPDATEINIFILE_SENDCHANGE)) {
        throw "SystemParametersInfo failed (Win32 error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
}

function Set-LockScreenImage {
    param([Parameter(Mandatory)][string]$ImagePath)

    if ($PSVersionTable.PSEdition -ne 'Desktop') {
        throw 'The lock screen API needs Windows PowerShell 5.1 (powershell.exe), not PowerShell 7.'
    }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    $null = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]

    # WinRT async calls -> .NET Task via WindowsRuntimeSystemExtensions.AsTask
    $asTaskMethods = [System.WindowsRuntimeSystemExtensions].GetMethods() |
        Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
    $asTaskOperation = ($asTaskMethods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $asTaskAction    = ($asTaskMethods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' })[0]

    $fileTask = $asTaskOperation.MakeGenericMethod([Windows.Storage.StorageFile]).Invoke(
        $null, @([Windows.Storage.StorageFile]::GetFileFromPathAsync($ImagePath)))
    $fileTask.Wait(-1) | Out-Null

    $setTask = $asTaskAction.Invoke($null, @([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($fileTask.Result)))
    $setTask.Wait(-1) | Out-Null
}

try {
    $csp = Get-ItemProperty -Path $CspKey -ErrorAction SilentlyContinue
    $imagePath = $csp.DesktopImagePath
    if (-not $imagePath) { Write-Log 'No DesktopImagePath in PersonalizationCSP yet, nothing to apply.' -Level WARN; exit 0 }
    if (-not (Test-Path $imagePath)) { throw "Wallpaper file not found: $imagePath" }

    Set-DesktopWallpaper -ImagePath $imagePath
    Write-Log "Desktop wallpaper applied: $imagePath"

    try {
        Set-LockScreenImage -ImagePath $imagePath
        Write-Log 'Lock screen image applied.'
    } catch {
        # When the CSP lock screen policy is active, Windows may refuse the per-user call; the CSP still applies
        Write-Log "Lock screen not applied per-user: $($_.Exception.Message)" -Level WARN
    }
} catch {
    Write-Log $_.Exception.Message -Level ERROR
    exit 1
}
