# Shared settings and helpers, dot-sourced by the other scripts.

$script:RepoRoot         = $PSScriptRoot
$script:WallpaperDir     = Join-Path $RepoRoot 'wallpapers'
$script:LogDir           = Join-Path $RepoRoot 'logs'
$script:LogFile          = Join-Path $LogDir 'DesktopSwitcher.log'
$script:CspKey           = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
$script:TaskPath         = '\DesktopSwitcher\'
$script:DownloadTaskName = 'Download'   # runs as SYSTEM: Unsplash download + CSP registry
$script:ApplyTaskName    = 'Apply'      # runs as the user: immediate desktop + lock screen refresh
# User mode (no admin): one task per user, 'Switch-<name>', does download + apply (see Get-UserTaskName)
# Wikimedia requires a descriptive User-Agent with contact info (URL or email); without it all
# requests from one IP share 10 req/min, with it the client gets 200 req/min. Sent to Unsplash too.
$script:UserAgent        = 'DesktopSwitcher/1.0 (https://github.com/gerardv/DesktopSwitcher) WindowsPowerShell/{0}' -f $PSVersionTable.PSVersion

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

function Get-UserTaskName {
    # User-mode task name; per user, so two people on one PC don't overwrite each other's task
    param([Parameter(Mandatory)][string]$UserId)
    'Switch-' + ($UserId -split '\\')[-1]
}

function Get-DesktopSwitcherConfig {
    Import-PowerShellDataFile -Path (Join-Path $RepoRoot 'DesktopSwitcher.config.psd1')
}

function Get-UnsplashAccessKey {
    # The key from DesktopSwitcher.local.ps1. -Optional: return $null instead of throwing when absent.
    param([switch]$Optional)
    $localFile = Join-Path $RepoRoot 'DesktopSwitcher.local.ps1'
    $UnsplashAccessKey = $null
    if (Test-Path $localFile) { . $localFile }
    if ([string]::IsNullOrWhiteSpace($UnsplashAccessKey) -or $UnsplashAccessKey -like '<*>') {
        if ($Optional) { return $null }
        throw "`$UnsplashAccessKey is not set in $localFile - run Setup.cmd, or copy DesktopSwitcher.local.ps1.example and fill it in."
    }
    $UnsplashAccessKey
}

function Get-UnsplashHeaders {
    param([string]$AccessKey = (Get-UnsplashAccessKey))
    @{
        Authorization    = "Client-ID $AccessKey"
        'Accept-Version' = 'v1'
    }
}

function Get-PhotoProvider {
    # 'Unsplash' or 'Commons'. Auto = Unsplash when an access key is configured, else Wikimedia Commons.
    param([Parameter(Mandatory)]$Config)
    $provider = if ($Config.Provider) { "$($Config.Provider)" } else { 'Auto' }
    switch ($provider) {
        'Auto'     { if (Get-UnsplashAccessKey -Optional) { 'Unsplash' } else { 'Commons' } }
        'Unsplash' { 'Unsplash' }
        'Commons'  { 'Commons' }
        default    { throw "Unknown Provider '$provider' in DesktopSwitcher.config.psd1 (use Auto, Unsplash or Commons)" }
    }
}

function Invoke-JsonApi {
    # GET a JSON API endpoint and return the parsed JSON.
    # Not Invoke-RestMethod: Unsplash sends 'application/json' without a charset, and Windows
    # PowerShell 5.1 then decodes the body as ISO-8859-1 (an o-acute shows up as 'A-tilde + superscript 3'). Decoding the raw
    # bytes as UTF-8 ourselves avoids that.
    param(
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        [hashtable]$Body
    )
    $params = @{ Method = 'Get'; Uri = $Uri; Headers = $Headers; UserAgent = $UserAgent; UseBasicParsing = $true }
    if ($Body) { $params.Body = $Body }
    $response = Invoke-WebRequest @params
    $result   = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray()) | ConvertFrom-Json
    $result   # via a variable, so a JSON array is enumerated (5.1's ConvertFrom-Json emits it as one object)
}

# --- Unsplash ---------------------------------------------------------------------------------

function Get-UnsplashPhoto {
    # Picks a random photo from one random configured topic/collection. Returns the common photo object
    # (see Switch-Wallpaper.ps1): Id, ImageUrl, Title, Caption, ReportUrl/ReportHeaders, Info.
    param([Parameter(Mandatory)]$Config)
    $headers = Get-UnsplashHeaders

    $sources = New-Object System.Collections.Generic.List[object]
    foreach ($t in @($Config.Topics))      { if ($t) { $sources.Add([pscustomobject]@{ Kind = 'topics';      Value = "$t" }) } }
    foreach ($c in @($Config.Collections)) { if ($c) { $sources.Add([pscustomobject]@{ Kind = 'collections'; Value = "$c" }) } }
    if ($sources.Count -eq 0) {
        throw 'No Topics or Collections in DesktopSwitcher.config.psd1 - use Find-UnsplashCollection.ps1 to look them up.'
    }

    $source   = $sources | Get-Random
    $sourceId = $source.Value
    if ($source.Kind -eq 'topics') {
        # /photos/random wants topic IDs; /topics/{id_or_slug} resolves a slug
        $sourceId = (Invoke-JsonApi -Uri "https://api.unsplash.com/topics/$([uri]::EscapeDataString($source.Value))" -Headers $headers).id
    }
    Write-Log "Source: Unsplash $($source.Kind) '$($source.Value)' ($sourceId)"

    $photo = Invoke-JsonApi -Uri 'https://api.unsplash.com/photos/random' -Headers $headers -Body @{
        ($source.Kind) = $sourceId
        orientation    = $Config.Orientation
        content_filter = 'high'
    }
    Write-Log "Picked photo $($photo.id) by $($photo.user.name) ($($photo.links.html))"

    $title = Get-UnsplashTitle -Photo $photo
    [pscustomobject]@{
        Id            = "$($photo.id)"
        # urls.raw accepts imgix parameters for size/quality; fit=max never upscales
        ImageUrl      = '{0}&w={1}&q={2}&fm=jpg&fit=max' -f $photo.urls.raw, $Config.Width, $Config.Quality
        Title         = $title
        Caption       = @(Get-UnsplashCaption -Photo $photo)
        # Unsplash API guidelines: report each used photo via download_location
        ReportUrl     = $photo.links.download_location
        ReportHeaders = $headers
        Info          = [ordered]@{
            id           = $photo.id
            provider     = 'Unsplash'
            source       = "$($source.Kind)/$($source.Value)"
            description  = if ($photo.description) { $photo.description } else { $photo.alt_description }
            caption      = $title
            photographer = if ($photo.user.name) { $photo.user.name } else { $photo.user.username }
            profile      = $photo.user.links.html
            photo        = $photo.links.html
        }
    }
}

function Get-UnsplashTitle {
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

function Get-UnsplashCaption {
    # Caption lines for a photo: the title (if any), then the attribution in the format the
    # Unsplash API guidelines ask for. One line comes out as a bare string: callers wrap in @().
    param([Parameter(Mandatory)]$Photo)
    $by = "$($Photo.user.name)".Trim()
    if (-not $by) { $by = "$($Photo.user.username)".Trim() }
    $credit = if ($by) { "Photo by $by on Unsplash" } else { 'Photo on Unsplash' }
    @((Get-UnsplashTitle -Photo $Photo), $credit) | Where-Object { $_ }
}

# --- Wikimedia Commons ------------------------------------------------------------------------

function ConvertFrom-CommonsHtml {
    # extmetadata values are HTML fragments: strip tags, decode entities, collapse whitespace
    param([string]$Html)
    $text = [Net.WebUtility]::HtmlDecode(($Html -replace '<[^>]+>', ' '))
    # Tags become spaces (<br> must separate words), which leaves 'Vang Vieng , Laos' and '( Elanus )'
    (($text -replace '\s+', ' ') -replace ' ([,.;:!?)])', '$1' -replace '\( ', '(').Trim()
}

function Get-CommonsTitle {
    # First sentence of the (English) description, without URLs; else the file title (ObjectName).
    param([Parameter(Mandatory)]$Metadata)
    $desc = ConvertFrom-CommonsHtml $Metadata.ImageDescription.value
    $desc = ($desc -split 'https?://|www\.')[0].Trim()
    # Descriptions are often long: drop asides in parentheses (Latin names, '(St. Paraskeva)')
    $desc = ($desc -replace '\s*\([^()]*\)', '').Trim()
    # First sentence: '. ' + capital, at least 15 chars in, not after an abbreviation ('St. Mary')
    $m = [regex]::Match($desc, '^(.{15,}?(?<!\b(?:St|Ste|Mt|Dr|Mr|Mrs|No|ca|approx))[.!?])\s+\p{Lu}')
    if ($m.Success) { $desc = $m.Groups[1].Value }
    # Then cut at the last comma before 80 chars, so it ends on a whole phrase; whatever is still
    # too wide for the caption gets an ellipsis there
    if ($desc.Length -gt 80) {
        $cut = $desc.LastIndexOf(', ', 80)
        if ($cut -ge 30) { $desc = $desc.Substring(0, $cut) }
    }
    $title = $desc.TrimEnd('.', ' ', ',', ':', ';', '-')
    if (-not $title) { $title = ConvertFrom-CommonsHtml $Metadata.ObjectName.value }
    if (-not $title) { return $null }
    $title.Substring(0, 1).ToUpper() + $title.Substring(1)
}

function Get-CommonsPhoto {
    # Picks a random featured picture from one random configured category, in a single API call:
    # the search engine sorts randomly and filters on size/type server-side. Returns the common photo
    # object (see Get-UnsplashPhoto). Category 'mountains' = 'Category:Featured pictures of mountains';
    # a trailing '*' includes subcategories (deepcat), which also drags in less fitting photos.
    param([Parameter(Mandatory)]$Config)
    $categories = @($Config.CommonsCategories | Where-Object { $_ })
    if ($categories.Count -eq 0) { throw 'No CommonsCategories in DesktopSwitcher.config.psd1' }
    $category = "$($categories | Get-Random)"

    $deep = $category.EndsWith('*')
    $name = $category.TrimEnd('*').Trim()
    if ($name -notmatch '^Featured pictures') { $name = "Featured pictures of $name" }
    $minWidth = 2560
    $search   = '{0}:"{1}" filew:>{2} filemime:image/jpeg' -f $(if ($deep) { 'deepcat' } else { 'incategory' }), $name, ($minWidth - 1)
    Write-Log "Source: Commons '$name'$(if ($deep) { ' + subcategories' })"

    $result = Invoke-JsonApi -Uri 'https://commons.wikimedia.org/w/api.php' -Body @{
        action                 = 'query'
        format                 = 'json'
        formatversion          = 2
        generator              = 'search'
        gsrsearch              = $search
        gsrnamespace           = 6          # File:
        gsrsort                = 'random'
        gsrlimit               = 20
        prop                   = 'imageinfo'
        iiprop                 = 'url|size|extmetadata'
        iiurlwidth             = $Config.Width
        iiextmetadatafilter    = 'ObjectName|ImageDescription|Artist|LicenseShortName'
        iiextmetadatalanguage  = 'en'
    }
    if ($result.error) { throw "Commons API: $($result.error.code) - $($result.error.info)" }

    # Landscape only, no panoramas: Fill would show a narrow slice of a 4:1 image
    $candidates = @($result.query.pages | Where-Object {
        $ii = $_.imageinfo[0]
        $ii -and $ii.height -gt 0 -and ($ii.width / $ii.height) -ge 1.3 -and ($ii.width / $ii.height) -le 2.4
    })
    if ($candidates.Count -eq 0) { throw "No landscape photo of at least $minWidth px found in '$name' (search: $search)" }
    $page = $candidates | Get-Random
    $ii   = $page.imageinfo[0]
    $meta = $ii.extmetadata

    $title   = Get-CommonsTitle -Metadata $meta
    $artist  = ConvertFrom-CommonsHtml $meta.Artist.value
    $license = ConvertFrom-CommonsHtml $meta.LicenseShortName.value
    # Attribution as the CC licences ask: author, licence, source (the page link goes into the .json)
    $credit  = 'Photo: ' + ((@($artist, $license, 'Wikimedia Commons') | Where-Object { $_ }) -join ', ')
    Write-Log "Picked photo $($page.pageid) by $artist ($($ii.descriptionurl))"

    [pscustomobject]@{
        Id            = "commons-$($page.pageid)"
        # A width above the original returns the original; thumbnails keep the JPEG format
        ImageUrl      = if ($ii.thumburl) { $ii.thumburl } else { $ii.url }
        Title         = $title
        Caption       = @(@($title, $credit) | Where-Object { $_ })
        ReportUrl     = $null
        ReportHeaders = $null
        Info          = [ordered]@{
            id           = $page.pageid
            provider     = 'Wikimedia Commons'
            source       = $category
            description  = ConvertFrom-CommonsHtml $meta.ImageDescription.value
            caption      = $title
            photographer = $artist
            license      = $license
            photo        = $ii.descriptionurl
        }
    }
}

# --- Caption ----------------------------------------------------------------------------------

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
        # Grayscale JPEGs (black-and-white photos, seen on Commons) load as 8bpp *indexed*, and GDI+
        # cannot draw on indexed images: redraw onto a 24-bit RGB copy first
        if ($img.PixelFormat -band [Drawing.Imaging.PixelFormat]::Indexed) {
            $rgb = New-Object Drawing.Bitmap $img.Width, $img.Height, ([Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $gr  = [Drawing.Graphics]::FromImage($rgb)
            $gr.DrawImage($img, 0, 0, $img.Width, $img.Height)
            $gr.Dispose(); $img.Dispose()
            $img = $rgb
        }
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
