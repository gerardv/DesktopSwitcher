<#
.SYNOPSIS
    Downloads a random wallpaper (Unsplash or Wikimedia Commons, see Provider in the config) and sets it as desktop and lock screen image
    through the PersonalizationCSP registry values (HKLM).

.DESCRIPTION
    Machine mode: runs as SYSTEM from the scheduled task \DesktopSwitcher\Download (hourly by default).
    Afterwards it starts \DesktopSwitcher\Apply, which runs in the logged-on user's session and
    refreshes the desktop and lock screen immediately (SYSTEM runs in Session 0 and cannot).

    User mode: whenever it runs as a normal user (the \DesktopSwitcher\Switch-<user> task, or by
    hand): applies the image itself via Set-UserWallpaper.ps1, and only touches the
    PersonalizationCSP to keep values left by a machine-mode install in step.

.PARAMETER UserOnly
    Force user mode, even when running as SYSTEM. Implied for any other account.

.PARAMETER NoApply
    Do not apply the image to the user session afterwards.
#>
[CmdletBinding()]
param(
    [switch]$UserOnly,
    [switch]$NoApply
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest very slow in 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

function Set-PersonalizationCsp {
    param([Parameter(Mandatory)][string]$ImagePath)

    if (-not (Test-Path $CspKey)) { New-Item -Path $CspKey -Force | Out-Null }
    foreach ($prefix in 'DesktopImage', 'LockScreenImage') {
        # Path/Url both point at the local file; Status = 1 tells Windows the image is ready to use
        New-ItemProperty -Path $CspKey -Name "${prefix}Path"   -Value $ImagePath -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $CspKey -Name "${prefix}Url"    -Value $ImagePath -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $CspKey -Name "${prefix}Status" -Value 1          -PropertyType DWord  -Force | Out-Null
    }
}

function Remove-OldWallpapers {
    param(
        [Parameter(Mandatory)][int]$KeepCount,
        [Parameter(Mandatory)][string]$CurrentPath
    )
    # File names start with a timestamp, so sorting by name = sorting by age
    Get-ChildItem -Path $WallpaperDir -Filter '*.jpg' |
        Sort-Object Name -Descending |
        Select-Object -Skip $KeepCount |
        Where-Object { $_.FullName -ne $CurrentPath } |
        ForEach-Object {
            Remove-Item -Path $_.FullName -Force
            Remove-Item -Path ([IO.Path]::ChangeExtension($_.FullName, '.json')) -Force -ErrorAction SilentlyContinue
            Write-Log "Removed old wallpaper $($_.Name)"
        }
}

try {
    # The mode follows WHO runs this, not how it was installed: a manual run has no task arguments.
    # SYSTEM (the Download task) = machine mode; any user (manual, or the user-mode task) = user mode.
    $machineMode = [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -and -not $UserOnly
    $config   = Get-DesktopSwitcherConfig
    $provider = Get-PhotoProvider -Config $config

    # 1. Pick a photo. Both providers return the same object: Id, ImageUrl, Title, Caption (lines),
    #    ReportUrl/ReportHeaders (Unsplash download tracking) and Info (attribution for the .json).
    $photo = if ($provider -eq 'Unsplash') { Get-UnsplashPhoto -Config $config } else { Get-CommonsPhoto -Config $config }

    # 2. Download it
    if (-not (Test-Path $WallpaperDir)) { New-Item -ItemType Directory -Path $WallpaperDir -Force | Out-Null }
    $baseName  = '{0:yyyyMMdd-HHmmss}_{1}' -f (Get-Date), $photo.Id
    $imagePath = Join-Path $WallpaperDir "$baseName.jpg"
    $tempPath  = "$imagePath.tmp"

    Invoke-WebRequest -Uri $photo.ImageUrl -OutFile $tempPath -UserAgent $UserAgent -UseBasicParsing
    if ((Get-Item $tempPath).Length -lt 10KB) { throw "Downloaded file is suspiciously small: $tempPath" }
    $caption = @($photo.Caption)
    Write-Log "Caption: $($caption -join ' | ')"
    if ($config.Caption -ne $false -and $caption.Count) {
        # A failing caption must not cost the new wallpaper: fall back to the plain image
        try {
            Add-PhotoCaption -Path $tempPath -Lines $caption
        } catch {
            Write-Log "Could not add caption: $($_.Exception.Message)" -Level WARN
            Remove-Item "$tempPath.caption" -Force -ErrorAction SilentlyContinue
        }
    }
    Move-Item -Path $tempPath -Destination $imagePath -Force

    # 3. Report the download where the provider asks for it (Unsplash API guidelines)
    if ($photo.ReportUrl) {
        try {
            Invoke-JsonApi -Uri $photo.ReportUrl -Headers $photo.ReportHeaders | Out-Null
        } catch {
            Write-Log "Could not report download: $($_.Exception.Message)" -Level WARN
        }
    }

    # Attribution next to the image
    $info = $photo.Info
    $info.downloadedAt = (Get-Date).ToString('o')
    $info | ConvertTo-Json | Set-Content -Path (Join-Path $WallpaperDir "$baseName.json") -Encoding UTF8

    # 4. Machine mode: point the PersonalizationCSP at the new image (HKLM, normally needs admin)
    if ($machineMode) {
        Set-PersonalizationCsp -ImagePath $imagePath
        Write-Log "PersonalizationCSP set to $imagePath"
    } elseif ((Get-ItemProperty -Path $CspKey -ErrorAction SilentlyContinue).DesktopImagePath) {
        # Values left by a machine-mode install win at every logon/policy refresh: keep them on this
        # image where allowed (some managed PCs grant Users write access to this key)
        try {
            Set-PersonalizationCsp -ImagePath $imagePath
            Write-Log "PersonalizationCSP (left by machine mode) updated to $imagePath"
        } catch {
            Write-Log "PersonalizationCSP values from machine mode can't be updated without admin rights; they bring back an older image at logon. Remove them in an elevated PowerShell: Remove-Item '$CspKey'" -Level WARN
        }
    }

    # 5. Housekeeping
    Remove-OldWallpapers -KeepCount $config.KeepCount -CurrentPath $imagePath

    # 6. Let the user session pick it up right away: directly when running as a user (we ARE the
    #    user), via the Apply task in machine mode (SYSTEM can't reach the user's session)
    if (-not $machineMode -and -not $NoApply) {
        & (Join-Path $PSScriptRoot 'Set-UserWallpaper.ps1') -ImagePath $imagePath
        if ($LASTEXITCODE) { exit $LASTEXITCODE }
    } elseif (-not $NoApply) {
        try {
            Start-ScheduledTask -TaskPath $TaskPath -TaskName $ApplyTaskName
            Write-Log "Started task $TaskPath$ApplyTaskName"
        } catch {
            Write-Log "Could not start $TaskPath$ApplyTaskName (user not logged on?): $($_.Exception.Message)" -Level WARN
        }
    }
} catch {
    $status = $null
    if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
    if ($status -eq 429) {
        # Rate limited: not an error worth alarming about, the next run simply tries again
        Write-Log "Rate limited by the photo provider (HTTP 429) - keeping the current wallpaper" -Level WARN
        if ($tempPath -and (Test-Path $tempPath)) { Remove-Item $tempPath -Force -ErrorAction SilentlyContinue }
        exit 0
    }
    Write-Log $_.Exception.Message -Level ERROR
    if ($tempPath -and (Test-Path $tempPath)) { Remove-Item $tempPath -Force -ErrorAction SilentlyContinue }
    exit 1
}
