# Shared settings and helpers, dot-sourced by the other scripts.

$script:RepoRoot         = $PSScriptRoot
$script:WallpaperDir     = Join-Path $RepoRoot 'wallpapers'
$script:LogDir           = Join-Path $RepoRoot 'logs'
$script:LogFile          = Join-Path $LogDir 'DesktopSwitcher.log'
$script:CspKey           = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
$script:TaskPath         = '\DesktopSwitcher\'
$script:DownloadTaskName = 'Download'   # runs as SYSTEM: Unsplash download + CSP registry
$script:ApplyTaskName    = 'Apply'      # runs as the user: immediate desktop + lock screen refresh

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] [{2}] {3}' -f (Get-Date), $Level, [Environment]::UserName, $Message
    Write-Host $line
    try {
        if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
        # Simple rotation: keep one previous log of ~1 MB
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 1MB) {
            Move-Item -Path $LogFile -Destination "$LogFile.old" -Force
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch {
        # Logging must never break the actual work
    }
}

function Get-DesktopSwitcherConfig {
    Import-PowerShellDataFile -Path (Join-Path $RepoRoot 'DesktopSwitcher.config.psd1')
}

function Get-UnsplashAccessKey {
    $localFile = Join-Path $RepoRoot 'DesktopSwitcher.local.ps1'
    if (-not (Test-Path $localFile)) {
        throw "Missing $localFile - copy DesktopSwitcher.local.ps1.example and fill in your Unsplash access key."
    }
    . $localFile
    if ([string]::IsNullOrWhiteSpace($UnsplashAccessKey) -or $UnsplashAccessKey -like '<*>') {
        throw "`$UnsplashAccessKey is not set in $localFile"
    }
    $UnsplashAccessKey
}

function Get-UnsplashHeaders {
    @{
        Authorization    = "Client-ID $(Get-UnsplashAccessKey)"
        'Accept-Version' = 'v1'
    }
}

function Invoke-UnsplashApi {
    # GET an Unsplash API endpoint and return the parsed JSON.
    # Not Invoke-RestMethod: Unsplash sends 'application/json' without a charset, and Windows
    # PowerShell 5.1 then decodes the body as ISO-8859-1 (an o-acute shows up as 'A-tilde + superscript 3'). Decoding the raw
    # bytes as UTF-8 ourselves avoids that.
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][hashtable]$Headers,
        [hashtable]$Body
    )
    $params = @{ Method = 'Get'; Uri = $Uri; Headers = $Headers; UseBasicParsing = $true }
    if ($Body) { $params.Body = $Body }
    $response = Invoke-WebRequest @params
    $result   = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray()) | ConvertFrom-Json
    $result   # via a variable, so a JSON array is enumerated (5.1's ConvertFrom-Json emits it as one object)
}

function Get-PhotoTitle {
    # What/where for a photo, or $null. Every field can be null/missing on Unsplash, so fall back:
    # location.name -> city, country -> alt_description -> description (only when short and plain).
    param([Parameter(Mandatory)]$Photo)
    $loc   = $Photo.location
    $title = "$($loc.name)".Trim()
    # location.name is free text, sometimes a full street address ('7 Eysturi a Veg, Gjogv 476, ...');
    # then prefer the structured city/country when present. Also used when the name is missing.
    $place = @(@($loc.city, $loc.country) | Where-Object { "$_".Trim() } | ForEach-Object { "$_".Trim() })
    if ((-not $title -or $title -match '\d') -and $place.Count) { $title = $place -join ', ' }
    if (-not $title) { $title = "$($Photo.alt_description)".Trim() }
    if (-not $title) {
        # description is the photographer's free text: use only its first line, if short and URL-free
        $first = ("$($Photo.description)" -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
        if ($first -and $first.Trim().Length -le 80 -and $first -notmatch 'https?://|www\.|@') { $title = $first }
    }
    if (-not $title) { return $null }
    $title = ($title -replace '\s+', ' ').Trim()
    $title.Substring(0, 1).ToUpper() + $title.Substring(1)
}

function Get-PhotoCaption {
    # Caption lines for a photo: the title (if any), then the attribution in the format the
    # Unsplash API guidelines ask for. One line comes out as a bare string: callers wrap in @().
    param([Parameter(Mandatory)]$Photo)
    $by = "$($Photo.user.name)".Trim()
    if (-not $by) { $by = "$($Photo.user.username)".Trim() }
    $credit = if ($by) { "Photo by $by on Unsplash" } else { 'Photo on Unsplash' }
    @((Get-PhotoTitle -Photo $Photo), $credit) | Where-Object { $_ }
}

function Add-PhotoCaption {
    # Draws the caption lines bottom-right on a JPEG, on a semi-transparent band, and saves it in place.
    # Sizes scale with the image width (Fill scales the image to the screen width in the common case).
    # Wallpaper and lock screen use Fill, which crops whatever does not fit the screen's aspect ratio;
    # the caption is placed inside the part that stays visible on both 16:9 and 16:10 screens.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Lines,
        [int]$Quality = 92
    )
    Add-Type -AssemblyName System.Drawing

    # Load from a memory copy, so the file itself is not locked while we write the result
    $stream = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($Path))
    $img    = [Drawing.Image]::FromStream($stream)
    $g = $null; $fonts = @(); $band = $null; $shape = $null
    try {
        $w = $img.Width; $h = $img.Height

        # Visible area = intersection of the Fill crops for 16:9 and 16:10
        $visW = $w; $visH = $h
        foreach ($aspect in (16 / 9), (16 / 10)) {
            if ($w / $h -gt $aspect) { $visW = [Math]::Min($visW, $h * $aspect) }
            else                     { $visH = [Math]::Min($visH, $w / $aspect) }
        }
        $right  = $w - ($w - $visW) / 2 - $visW * 0.025   # 2.5% from the visible right edge
        $bottom = $h - ($h - $visH) / 2 - $visH * 0.07    # 7% up: clears the taskbar and lock screen icons
        $maxTextW = $visW * 0.45

        $g = [Drawing.Graphics]::FromImage($img)
        $g.SmoothingMode     = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAlias

        $px    = [Drawing.GraphicsUnit]::Pixel
        $fonts = @(
            (New-Object Drawing.Font('Segoe UI Semibold', [float]($visW * 0.0105), [Drawing.FontStyle]::Regular, $px)),
            (New-Object Drawing.Font('Segoe UI',          [float]($visW * 0.0080), [Drawing.FontStyle]::Regular, $px))
        )
        $fmt = [Drawing.StringFormat]::GenericTypographic   # tight measuring, no extra GDI+ padding

        # Fit each line within the maximum width (shorten with an ellipsis), then measure it.
        # @(...) is essential: with one line the loop yields a bare PSCustomObject, whose .Count is
        # $null in 5.1 -> the drawing loop below ran zero times and left an empty band.
        $items = @(for ($i = 0; $i -lt $Lines.Count; $i++) {
            $font = $fonts[[Math]::Min($i, 1)]
            $text = $Lines[$i]
            while ($text.Length -gt 4 -and $g.MeasureString($text, $font, [int]::MaxValue, $fmt).Width -gt $maxTextW) {
                $text = $text.Substring(0, $text.Length - 2).TrimEnd() + [char]0x2026
            }
            $size = $g.MeasureString($text, $font, [int]::MaxValue, $fmt)
            [pscustomobject]@{ Text = $text; Font = $font; W = $size.Width; H = $font.GetHeight($g) }
        })

        $pad   = $fonts[0].Size * 0.6
        $gap   = $fonts[0].Size * 0.15
        $textW = ($items | Measure-Object W -Maximum).Maximum
        $textH = ($items | Measure-Object H -Sum).Sum + $gap * ($items.Count - 1)
        $boxW  = $textW + 2 * $pad
        $boxH  = $textH + 2 * $pad
        $boxX  = $right - $boxW
        $boxY  = $bottom - $boxH

        # Rounded semi-transparent band
        $r    = $pad
        $shape = New-Object Drawing.Drawing2D.GraphicsPath
        $shape.AddArc($boxX, $boxY, 2 * $r, 2 * $r, 180, 90)
        $shape.AddArc($boxX + $boxW - 2 * $r, $boxY, 2 * $r, 2 * $r, 270, 90)
        $shape.AddArc($boxX + $boxW - 2 * $r, $boxY + $boxH - 2 * $r, 2 * $r, 2 * $r, 0, 90)
        $shape.AddArc($boxX, $boxY + $boxH - 2 * $r, 2 * $r, 2 * $r, 90, 90)
        $shape.CloseFigure()
        $band = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(140, 0, 0, 0))
        $g.FillPath($band, $shape)

        # Text, right-aligned within the band; the credit line slightly dimmer
        $y = $boxY + $pad
        for ($i = 0; $i -lt $items.Count; $i++) {
            $alpha = if ($i -eq 0) { 255 } else { 215 }
            $brush = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb($alpha, 255, 255, 255))
            $g.DrawString($items[$i].Text, $items[$i].Font, $brush, [float]($right - $pad - $items[$i].W), [float]$y, $fmt)
            $brush.Dispose()
            $y += $items[$i].H + $gap
        }

        # Save as JPEG via a temp file, so a failed save never leaves a half-written image behind
        $codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
        $enc   = New-Object Drawing.Imaging.EncoderParameters 1
        $enc.Param[0] = New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality, [long]$Quality)
        $img.Save("$Path.caption", $codec, $enc)
    } finally {
        foreach ($d in @($g, $band, $shape) + $fonts) { if ($d) { $d.Dispose() } }
        $img.Dispose(); $stream.Dispose()
    }
    Move-Item -Path "$Path.caption" -Destination $Path -Force
}
