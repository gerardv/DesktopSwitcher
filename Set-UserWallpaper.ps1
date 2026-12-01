<#
.SYNOPSIS
    Applies the current wallpaper to the current user's desktop and lock screen immediately.

.DESCRIPTION
    Machine mode: runs as the logged-on user from the scheduled task \DesktopSwitcher\Apply (at
    logon, and started by the Download task after each switch). User mode: called by
    Switch-Wallpaper.ps1 -UserOnly with -ImagePath. Must run in Windows PowerShell 5.1:
    PowerShell 7 cannot load the WinRT LockScreen API.

.PARAMETER ImagePath
    The image to apply. Default: the newest .jpg in wallpapers\ (file names start with a timestamp),
    which is also what the PersonalizationCSP points at in machine mode.
#>
[CmdletBinding()]
param(
    [string]$ImagePath
)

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
    $imagePath = $ImagePath
    if (-not $imagePath) {
        $imagePath = Get-ChildItem -Path $WallpaperDir -Filter '*.jpg' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $imagePath) { Write-Log "No wallpaper in $WallpaperDir yet, nothing to apply." -Level WARN; exit 0 }
    if (-not (Test-Path $imagePath)) { throw "Wallpaper file not found: $imagePath" }

    Set-DesktopWallpaper -ImagePath $imagePath
    Write-Log "Desktop wallpaper applied: $imagePath"

    try {
        Set-LockScreenImage -ImagePath $imagePath
        Write-Log 'Lock screen image applied.'
    } catch {
        # Windows may refuse the per-user call when a lock screen policy is active (the CSP in machine
        # mode, or a company policy); the desktop is set regardless
        Write-Log "Lock screen not applied per-user: $($_.Exception.Message)" -Level WARN
    }
} catch {
    Write-Log $_.Exception.Message -Level ERROR
    exit 1
}
