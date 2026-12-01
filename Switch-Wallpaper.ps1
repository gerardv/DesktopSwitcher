<#
.SYNOPSIS
    Downloads a random wallpaper from Unsplash and sets it as desktop and lock screen image
    through the PersonalizationCSP registry values (HKLM).

.DESCRIPTION
    Runs as SYSTEM from the scheduled task \DesktopSwitcher\Download (hourly by default).
    Afterwards it starts \DesktopSwitcher\Apply, which runs in the logged-on user's session and
    refreshes the desktop and lock screen immediately (SYSTEM runs in Session 0 and cannot).

.PARAMETER NoApply
    Do not start the per-user Apply task afterwards.
#>
[CmdletBinding()]
param(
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
    $config  = Get-DesktopSwitcherConfig
    $headers = Get-UnsplashHeaders

    $sources = New-Object System.Collections.Generic.List[object]
    foreach ($t in @($config.Topics))      { if ($t) { $sources.Add([pscustomobject]@{ Kind = 'topics';      Value = "$t" }) } }
    foreach ($c in @($config.Collections)) { if ($c) { $sources.Add([pscustomobject]@{ Kind = 'collections'; Value = "$c" }) } }
    if ($sources.Count -eq 0) {
        throw 'No Topics or Collections in DesktopSwitcher.config.psd1 - use Find-UnsplashCollection.ps1 to look them up.'
    }

    # 1. Pick one random source, then a random photo from it
    $source   = $sources | Get-Random
    $sourceId = $source.Value
    if ($source.Kind -eq 'topics') {
        # /photos/random wants topic IDs; /topics/{id_or_slug} resolves a slug
        $sourceId = (Invoke-UnsplashApi -Uri "https://api.unsplash.com/topics/$([uri]::EscapeDataString($source.Value))" -Headers $headers).id
    }
    Write-Log "Source: $($source.Kind) '$($source.Value)' ($sourceId)"

    $photo = Invoke-UnsplashApi -Uri 'https://api.unsplash.com/photos/random' -Headers $headers -Body @{
        ($source.Kind) = $sourceId
        orientation    = $config.Orientation
        content_filter = 'high'
    }
    Write-Log "Picked photo $($photo.id) by $($photo.user.name) ($($photo.links.html))"

    # 2. Download it (urls.raw accepts imgix parameters for size/quality; fit=max never upscales)
    if (-not (Test-Path $WallpaperDir)) { New-Item -ItemType Directory -Path $WallpaperDir -Force | Out-Null }
    $baseName  = '{0:yyyyMMdd-HHmmss}_{1}' -f (Get-Date), $photo.id
    $imagePath = Join-Path $WallpaperDir "$baseName.jpg"
    $tempPath  = "$imagePath.tmp"
    $imageUrl  = '{0}&w={1}&q={2}&fm=jpg&fit=max' -f $photo.urls.raw, $config.Width, $config.Quality

    Invoke-WebRequest -Uri $imageUrl -OutFile $tempPath -UseBasicParsing
    if ((Get-Item $tempPath).Length -lt 10KB) { throw "Downloaded file is suspiciously small: $tempPath" }
    $caption = @(Get-PhotoCaption -Photo $photo)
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

    # 3. Unsplash API guidelines: report the download via download_location
    try {
        Invoke-UnsplashApi -Uri $photo.links.download_location -Headers $headers | Out-Null
    } catch {
        Write-Log "Could not report download to Unsplash: $($_.Exception.Message)" -Level WARN
    }

    # Attribution next to the image
    [ordered]@{
        id           = $photo.id
        source       = "$($source.Kind)/$($source.Value)"
        description  = if ($photo.description) { $photo.description } else { $photo.alt_description }
        caption      = Get-PhotoTitle -Photo $photo
        photographer = if ($photo.user.name) { $photo.user.name } else { $photo.user.username }
        profile      = $photo.user.links.html
        photo        = $photo.links.html
        downloadedAt = (Get-Date).ToString('o')
    } | ConvertTo-Json | Set-Content -Path (Join-Path $WallpaperDir "$baseName.json") -Encoding UTF8

    # 4. Point the PersonalizationCSP at the new image
    Set-PersonalizationCsp -ImagePath $imagePath
    Write-Log "PersonalizationCSP set to $imagePath"

    # 5. Housekeeping
    Remove-OldWallpapers -KeepCount $config.KeepCount -CurrentPath $imagePath

    # 6. Let the user session pick it up right away
    if (-not $NoApply) {
        try {
            Start-ScheduledTask -TaskPath $TaskPath -TaskName $ApplyTaskName
            Write-Log "Started task $TaskPath$ApplyTaskName"
        } catch {
            Write-Log "Could not start $TaskPath$ApplyTaskName (user not logged on?): $($_.Exception.Message)" -Level WARN
        }
    }
} catch {
    Write-Log $_.Exception.Message -Level ERROR
    if ($tempPath -and (Test-Path $tempPath)) { Remove-Item $tempPath -Force -ErrorAction SilentlyContinue }
    exit 1
}
